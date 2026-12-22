import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';

import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Services/transcription_service.dart';

/// Verbal import screen: pick audio or video files from the device and send
/// them to the transcription queue.
///
/// pubspec.yaml:
///   file_picker: ^13.0.0     (static API: FilePicker.pickFiles(), which returns
///                             a List<PlatformFile>. Older versions used
///                             FilePicker.platform.pickFiles(allowMultiple: true)
///                             and FilePickerResult, so upgrade with
///                             `flutter pub upgrade --major-versions file_picker`)
///   just_audio: ^0.9.36      (already used by the Transcript page; here it
///                             only reads each file's duration)
///   ffmpeg_kit_flutter_new_audio   (used by MediaSegmenter; Android minSdk 24)
///
/// How it works:
/// - "Browse device files", "Audio" and "Video" open the system file picker
///   (multiple selection). Nothing needs extra permissions on Android 13+.
/// - Each file shows its real size and, when it can be read, its duration.
/// - Files are checked before they are queued: unsupported formats, and files
///   over [TranscriptionService.maxImportBytes] (300 MB), are shown in red and
///   cannot be selected.
/// - "Transcribe" copies every selected file into the app and adds it to
///   `TranscriptQueue.instance`; the Queue page then uploads and transcribes them one
///   by one. Closing this page does not cancel anything.
///
/// Large files and video: MediaSegmenter extracts the audio on the phone and
/// sends it in 10-minute pieces.
class ImportPage extends StatefulWidget {
  const ImportPage({super.key});

  /// Opened after the files were added.
  static const String nextRoute = '/queue';

  /// Route opened by the queue button.
  static const String queueRoute = '/queue';

  @override
  State<ImportPage> createState() => _ImportPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color secondaryBg = Color(0xFF22251F);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color accent2 = Color(0xFF89966A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

/// Formats the app can read (FFmpeg converts them before upload).
const Set<String> _supported = {
  'mp3', 'mp4', 'mpeg', 'mpga', 'm4a', 'wav', 'webm', 'flac', 'ogg',
  'aac', 'mov', 'mkv', '3gp',
};
const Set<String> _videoExt = {'mp4', 'webm', 'mov', 'mkv', '3gp'};

const int _maxMb = TranscriptionService.maxImportBytes ~/ 1048576;

enum _Status { ready, tooLarge, unsupported }

class _FileItem {
  final int id;
  final String name;
  final String path;
  final int sizeBytes;
  Duration? duration;
  bool probing;
  _Status status;
  bool selected;
  bool removing = false;

  _FileItem({
    required this.id,
    required this.name,
    required this.path,
    required this.sizeBytes,
    required this.status,
    this.probing = false,
    this.selected = true,
  });

  String get ext =>
      name.contains('.') ? name.split('.').last.toLowerCase() : '';
  bool get isVideo => _videoExt.contains(ext);
  String get title =>
      name.contains('.') ? name.substring(0, name.lastIndexOf('.')) : name;
}

class _ImportPageState extends State<ImportPage> with TickerProviderStateMixin {
  late final AnimationController _intro;
  late final AnimationController _loop;
  late final AnimationController _exit;

  int _nextId = 1;
  bool _dropPressed = false;
  bool _picking = false;
  bool _starting = false;
  String? _notice;

  final List<_FileItem> _files = [];

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..forward();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2600),
    )..repeat();
    _exit = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
    TranscriptQueue.instance.ensureLoaded();
  }

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    _exit.dispose();
    super.dispose();
  }

  // ---------- picking ----------

  Future<void> _pick({FileType type = FileType.custom}) async {
    if (_picking || _starting) return;
    setState(() {
      _picking = true;
      _notice = null;
    });
    try {
      // pickFiles() allows several files and returns an empty list when the
      // user cancels.
      final List<PlatformFile> picked = await FilePicker.pickFiles(
        type: type,
        allowedExtensions: type == FileType.custom ? _supported.toList() : null,
      );
      if (picked.isEmpty) return; // cancelled
      int skipped = 0;
      for (final f in picked) {
        final String? path = f.path;
        if (path == null) {
          skipped++;
          continue;
        }
        if (_files.any((x) => x.path == path && !x.removing)) continue;
        // v13 replaced PlatformFile.size with length() (null = unknown).
        final int size =
            f.lengthSync() ?? await f.length() ?? await File(path).length();
        _addFile(f.name, path, size);
      }
      if (skipped > 0 && mounted) {
        setState(() => _notice =
            '$skipped ${skipped == 1 ? 'file' : 'files'} could not be read from the picker.');
      }
    } catch (e) {
      if (mounted) setState(() => _notice = 'Could not open the file picker: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  void _addFile(String name, String path, int size) {
    final item = _FileItem(
      id: _nextId++,
      name: name,
      path: path,
      sizeBytes: size,
      status: _Status.ready,
    );
    if (!_supported.contains(item.ext)) {
      item.status = _Status.unsupported;
      item.selected = false;
    } else if (size > TranscriptionService.maxImportBytes) {
      item.status = _Status.tooLarge;
      item.selected = false;
    } else {
      item.probing = true;
      _probe(item);
    }
    setState(() => _files.add(item));
  }

  /// Reads the duration (best effort, a few seconds at most).
  Future<void> _probe(_FileItem it) async {
    final player = AudioPlayer();
    try {
      it.duration =
          await player.setFilePath(it.path).timeout(const Duration(seconds: 4));
    } catch (_) {
      it.duration = null;
    } finally {
      try {
        await player.dispose();
      } catch (_) {}
    }
    it.probing = false;
    if (mounted) setState(() {});
  }

  // ---------- actions ----------

  void _toggleSelect(_FileItem f) {
    if (f.status != _Status.ready) return;
    setState(() => f.selected = !f.selected);
  }

  Future<void> _remove(_FileItem f) async {
    setState(() => f.removing = true);
    await Future<void>.delayed(const Duration(milliseconds: 320));
    if (!mounted) return;
    setState(() => _files.remove(f));
  }

  List<_FileItem> get _chosen => _files
      .where((f) => f.selected && f.status == _Status.ready && !f.removing)
      .toList();

  int get _readyCount => _chosen.length;

  Future<void> _transcribe() async {
    if (_readyCount == 0 || _starting) return;
    setState(() {
      _starting = true;
      _notice = null;
    });
    try {
      for (final f in _chosen) {
        // Copies the file into the app and starts it when its turn comes.
        await TranscriptQueue.instance.add(path: f.path, title: f.title);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _starting = false;
          _notice = 'Could not add the files: $e';
        });
      }
      return;
    }
    await _cleanPickerCache();
    if (!mounted) return;
    await _exit.forward();
    if (!mounted) return;
    await Navigator.pushReplacementNamed(context, ImportPage.nextRoute);
  }

  /// The picker hands over copies stored in the app's cache folder. They were
  /// copied into the queue already, so delete them. Files outside the cache
  /// (your real originals) are never touched.
  Future<void> _cleanPickerCache() async {
    try {
      final String cache = (await getTemporaryDirectory()).path;
      for (final f in _chosen) {
        if (f.path.startsWith(cache)) {
          final file = File(f.path);
          if (await file.exists()) await file.delete();
        }
      }
    } catch (_) {}
  }

  // ---------- helpers ----------

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final double p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 22), child: child),
    );
  }

  String _fmtDuration(Duration d) {
    final String m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final String s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  String _fmtSize(int bytes) {
    final double mb = bytes / 1048576;
    if (mb >= 1000) return '${(mb / 1024).toStringAsFixed(1)} GB';
    return '${mb.toStringAsFixed(mb < 100 ? 1 : 0)} MB';
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      body: AnimatedBuilder(
        animation: Listenable.merge([_intro, _loop, _exit]),
        builder: (context, _) {
          return Opacity(
            opacity: 1 - _exit.value,
            child: SafeArea(
              child: Column(
                children: [
                  _enter(0.0, _topBar()),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                      physics: const BouncingScrollPhysics(),
                      children: [
                        _enter(0.05, _heading()),
                        const SizedBox(height: 18),
                        _enter(0.12, _dropArea()),
                        const SizedBox(height: 12),
                        _enter(0.20, _quickPick()),
                        if (_notice != null) _noticeCard(_notice!),
                        const SizedBox(height: 22),
                        _enter(0.26, _filesHeader()),
                        if (_files.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 20),
                            child: Text(
                              'No files yet. Choose audio or video above.',
                              style: TextStyle(color: _C.muted, fontSize: 13),
                            ),
                          ),
                        ..._files.map(_fileRow),
                        const SizedBox(height: 16),
                        _enter(0.40, _infoCard()),
                      ],
                    ),
                  ),
                  _enter(0.46, _bottomCta()),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------- sections ----------

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _RoundButton(
            icon: Icons.arrow_back_ios_new,
            iconSize: 18,
            label: 'Back',
            onTap: () => Navigator.maybePop(context),
          ),
          _RoundButton(
            icon: Icons.view_list_outlined,
            label: 'Processing queue',
            onTap: () => Navigator.pushNamed(context, ImportPage.queueRoute),
          ),
        ],
      ),
    );
  }

  Widget _heading() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Import',
          style: TextStyle(
            fontFamily: 'Newsreader',
            fontFamilyFallback: ['Georgia', 'serif'],
            fontSize: 34,
            height: 1.1,
            letterSpacing: -0.3,
            color: _C.text,
          ),
        ),
        SizedBox(height: 4),
        Text(
          'Add audio or video. We handle the rest in the background.',
          style: TextStyle(color: _C.textSecondary),
        ),
      ],
    );
  }

  Widget _dropArea() {
    // Gentle floating motion for the icon.
    final double bob = math.sin(_loop.value * 2 * math.pi) * 4;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _dropPressed = true),
      onTapCancel: () => setState(() => _dropPressed = false),
      onTapUp: (_) => setState(() => _dropPressed = false),
      onTap: () => _pick(),
      child: AnimatedScale(
        scale: _dropPressed ? 0.98 : 1,
        duration: const Duration(milliseconds: 150),
        child: CustomPaint(
          painter: _DashedBorderPainter(
            phase: _loop.value,
            color: _dropPressed ? _C.accent : _C.accent2,
            radius: 24,
          ),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 26, 20, 20),
            decoration: BoxDecoration(
              color: _C.accent.withOpacity(_dropPressed ? 0.09 : 0.05),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Column(
              children: [
                Transform.translate(
                  offset: Offset(0, bob),
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: _C.card,
                      shape: BoxShape.circle,
                      border: Border.all(color: _C.divider),
                    ),
                    child: const Icon(Icons.file_upload_outlined,
                        size: 26, color: _C.accent),
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Choose files to transcribe',
                  style: TextStyle(
                    fontFamily: 'Newsreader',
                    fontFamilyFallback: ['Georgia', 'serif'],
                    fontSize: 22,
                    color: _C.text,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  'MP3 · WAV · M4A · AAC · FLAC · OGG · MP4 · MOV · MKV · WEBM'
                  ' · up to $_maxMb MB each',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: _C.muted),
                ),
                const SizedBox(height: 16),
                Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  decoration: BoxDecoration(
                    color: _C.text,
                    borderRadius: BorderRadius.circular(26),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Browse device files',
                        style: TextStyle(
                          color: _C.bg,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      _picking
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2.2, color: _C.bg),
                            )
                          : const Icon(Icons.arrow_forward,
                              size: 20, color: _C.bg),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Opens the picker filtered to audio or to video.
  Widget _quickPick() {
    final items = <(IconData, String, FileType)>[
      (Icons.graphic_eq, 'Audio files', FileType.audio),
      (Icons.videocam_outlined, 'Video files', FileType.video),
    ];
    return Row(
      children: List.generate(items.length, (i) {
        final double p =
            _p(0.22 + i * 0.04, 0.50 + i * 0.04, Curves.easeOutBack);
        return Padding(
          padding: EdgeInsets.only(right: i == items.length - 1 ? 0 : 8),
          child: Transform.scale(
            scale: p.clamp(0.0, 1.05),
            child: _Pressable(
              onTap: () => _pick(type: items[i].$3),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: _C.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _C.divider),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(items[i].$1, size: 16, color: _C.textSecondary),
                    const SizedBox(width: 6),
                    Text(
                      items[i].$2,
                      style: const TextStyle(
                          fontSize: 13, color: _C.textSecondary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _noticeCard(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _C.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _C.error),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.warning_amber_rounded, size: 18, color: _C.error),
            const SizedBox(width: 10),
            Expanded(
              child: Text(text,
                  style: const TextStyle(fontSize: 13, color: _C.error)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filesHeader() {
    final int count = _files.where((f) => !f.removing).length;
    final int sel = _readyCount;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: Text(
              'Files, $count',
              key: ValueKey<int>(count),
              style: const TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 21,
                color: _C.text,
              ),
            ),
          ),
          Text(count == 0 ? '' : '$sel selected',
              style: const TextStyle(fontSize: 12, color: _C.muted)),
        ],
      ),
    );
  }

  Widget _fileRow(_FileItem f) {
    return TweenAnimationBuilder<double>(
      key: ValueKey<int>(f.id),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(offset: Offset((1 - v) * 40, 0), child: child),
      ),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        alignment: Alignment.topCenter,
        child: f.removing
            ? const SizedBox(width: double.infinity)
            : _fileContent(f),
      ),
    );
  }

  Widget _fileContent(_FileItem f) {
    final bool bad = f.status != _Status.ready;

    final parts = <String>[_fmtSize(f.sizeBytes)];
    switch (f.status) {
      case _Status.ready:
        if (f.duration != null) parts.add(_fmtDuration(f.duration!));
        parts.add(f.probing ? 'Reading…' : 'Ready');
        break;
      case _Status.tooLarge:
        parts.add('Over the $_maxMb MB limit');
        break;
      case _Status.unsupported:
        parts.add(f.ext.isEmpty ? 'Unknown format' : '.${f.ext} not supported');
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _C.divider)),
      ),
      child: Row(
        children: [
          _Check(
            on: f.selected && !bad,
            enabled: !bad,
            label: 'Select ${f.name}',
            onTap: () => _toggleSelect(f),
          ),
          const SizedBox(width: 12),
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: _C.secondaryBg,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              f.isVideo ? Icons.videocam_outlined : Icons.graphic_eq,
              size: 18,
              color: bad ? _C.error : _C.accent,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontWeight: FontWeight.w500, color: _C.text),
                ),
                const SizedBox(height: 2),
                Text(
                  parts.join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: bad ? _C.error : _C.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _MiniIconButton(
            icon: Icons.close,
            label: 'Remove ${f.name}',
            onTap: () => _remove(f),
          ),
        ],
      ),
    );
  }

  Widget _infoCard() {
    Widget line(IconData i, String t) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(i, size: 16, color: _C.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(t,
                    style: const TextStyle(
                        fontSize: 13, color: _C.textSecondary, height: 1.35)),
              ),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: Column(
        children: [
          line(Icons.translate,
              'The language is detected automatically for every file.'),
          line(Icons.cloud_upload_outlined,
              'Files upload in the background, one at a time. Follow them in the queue.'),
          line(Icons.info_outline,
              'Files up to $_maxMb MB are accepted. Your daily audio limit still applies.'),
        ],
      ),
    );
  }

  Widget _bottomCta() {
    final int n = _readyCount;
    final bool enabled = n > 0 && !_starting;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        color: _C.bg,
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: _Pressable(
        onTap: _transcribe,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 250),
          height: 54,
          padding: const EdgeInsets.symmetric(horizontal: 22),
          decoration: BoxDecoration(
            color: enabled || _starting ? _C.text : _C.card,
            borderRadius: BorderRadius.circular(27),
            border: enabled || _starting ? null : Border.all(color: _C.divider),
          ),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            transitionBuilder: (child, anim) => ScaleTransition(
              scale: anim,
              child: FadeTransition(opacity: anim, child: child),
            ),
            child: _starting
                ? const Center(
                    key: ValueKey('spin'),
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.4, color: _C.bg),
                    ),
                  )
                : Row(
                    key: ValueKey<int>(n),
                    mainAxisAlignment: enabled
                        ? MainAxisAlignment.spaceBetween
                        : MainAxisAlignment.center,
                    children: [
                      Text(
                        n == 0
                            ? 'Select files to continue'
                            : 'Transcribe $n ${n == 1 ? 'file' : 'files'}',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: enabled ? _C.bg : _C.muted,
                        ),
                      ),
                      if (enabled)
                        const Icon(Icons.arrow_forward,
                            size: 20, color: _C.bg),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

// ---------- widgets ----------

class _Pressable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  const _Pressable({required this.child, required this.onTap});

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _down = true),
      onTapCancel: () => setState(() => _down = false),
      onTapUp: (_) => setState(() => _down = false),
      onTap: widget.onTap,
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final double iconSize;
  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconSize = 20,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: _Pressable(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: _C.card,
            shape: BoxShape.circle,
            border: Border.all(color: _C.divider),
          ),
          child: Icon(icon, size: iconSize, color: _C.text),
        ),
      ),
    );
  }
}

class _MiniIconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _MiniIconButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: _Pressable(
        onTap: onTap,
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: _C.card,
            shape: BoxShape.circle,
            border: Border.all(color: _C.divider),
          ),
          child: Icon(icon, size: 16, color: _C.textSecondary),
        ),
      ),
    );
  }
}

class _Check extends StatelessWidget {
  final bool on;
  final bool enabled;
  final String label;
  final VoidCallback onTap;
  const _Check({
    required this.on,
    required this.enabled,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      checked: on,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 44,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              width: 22,
              height: 22,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: on ? _C.accent : Colors.transparent,
                border: Border.all(
                  color: !enabled
                      ? _C.divider
                      : (on ? _C.accent : _C.accent2),
                  width: 1.5,
                ),
              ),
              child: AnimatedScale(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                scale: on ? 1 : 0,
                child: const Icon(Icons.check, size: 14, color: _C.bg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dashed rounded border whose dashes slowly march around the edge.
class _DashedBorderPainter extends CustomPainter {
  final double phase; // 0..1 looping
  final Color color;
  final double radius;
  const _DashedBorderPainter({
    required this.phase,
    required this.color,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final RRect rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    ).deflate(0.75);

    final Path path = Path()..addRRect(rrect);
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round
      ..color = color;

    const double dash = 8;
    const double gap = 6;
    const double period = dash + gap;
    final double offset = phase * period * 2;

    for (final metric in path.computeMetrics()) {
      double d = -offset;
      while (d < metric.length) {
        final double start = math.max(0, d);
        final double end = math.min(metric.length, d + dash);
        if (end > start) {
          canvas.drawPath(metric.extractPath(start, end), paint);
        }
        d += period;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter old) =>
      old.phase != phase || old.color != color;
}