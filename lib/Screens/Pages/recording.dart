import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'package:verbal/Services/transcription_queue.dart';

/// Verbal recording screen with real microphone recording.
///
/// Setup:
///   pubspec.yaml  ->  record: ^5.1.0   (check pub.dev for the latest)
///                     path_provider: ^2.1.0
///   Android       ->  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
///                     in android/app/src/main/AndroidManifest.xml
///   iOS           ->  NSMicrophoneUsageDescription in ios/Runner/Info.plist
///
/// What is real:
/// - Audio is recorded to an .m4a (AAC, 16 kHz, 64 kbps) file in the temp
///   folder. 64 kbps keeps about 50 minutes under Groq's 25 MB free limit.
/// - The waveform and level chip use the real microphone amplitude.
/// - Pause / resume / stop control the real recorder.
/// - Discarding deletes the file.
/// - Retry (the refresh button) throws away the current take and starts a
///   brand new recording. It also works as "try again" after an error such as
///   a denied microphone permission.
/// - The top-right Import button leaves this screen and opens [importRoute].
///   If a recording is in progress, you are asked before it is discarded.
///
/// Animations: staggered entrance, live waveform, pulsing status dot, ripple
/// behind the pause button, morphing pause/play icon, dimming timer, and a
/// save button that morphs into a check.
///
/// Live word-by-word transcription is NOT possible with a file-upload API
/// such as Groq's Whisper, so the transcript is created after you stop (on the
/// queue). On save, the file is added to [TranscriptQueue] and the Queue page opens.
class RecordPage extends StatefulWidget {
  const RecordPage({super.key});

  /// Route opened after saving. The recording is added to the queue first,
  /// so the Queue page shows it uploading right away.
  static const String nextRoute = '/queue';

  /// Route opened by the Import button in the top-right corner.
  static const String importRoute = '/import';

  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color secondaryBg = Color(0xFF22251F);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color accent2 = Color(0xFF89966A);
  static const Color sand = Color(0xFFD6BE8C);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

class _RecordPageState extends State<RecordPage> with TickerProviderStateMixin {
  static const int _barCount = 38;
  static const Duration _tick = Duration(milliseconds: 70);

  // Recording quality. Bytes per second = bitRate / 8.
  static const int _bitRate = 64000;
  static const int _sampleRate = 16000;
  static const int _freeLimitBytes = 25 * 1024 * 1024; // Groq free tier

  late final AnimationController _intro;
  late final AnimationController _loop; // dot pulse + ripple
  late final AnimationController _pauseIcon; // pause <-> play morph
  late final AnimationController _exit;

  final TextEditingController _title =
      TextEditingController(text: 'Initial Recording');

  final AudioRecorder _recorder = AudioRecorder();
  StreamSubscription<Amplitude>? _ampSub;
  String? _path;
  double _micLevel = 0.05; // latest real microphone level 0..1

  Timer? _timer;
  bool _ready = false; // the recorder actually started
  bool _recording = true; // false while paused
  bool _saving = false;
  bool _saved = false;
  bool _retrying = false; // a restart is in progress
  String? _error; // shown instead of the info card when recording can't start

  Duration _elapsed = Duration.zero;
  // growable: true is required because _onTick calls removeAt(0).
  final List<double> _levels =
      List<double>.filled(_barCount, 0.05, growable: true);
  double _level = 0; // smoothed current level 0..1

  @override
  void initState() {
    super.initState();

    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..forward();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    )..repeat();
    _pauseIcon = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _exit = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );

    _timer = Timer.periodic(_tick, _onTick);
    _startRecording();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    // Fire and forget: make sure the microphone is released.
    _recorder.dispose();
    _intro.dispose();
    _loop.dispose();
    _pauseIcon.dispose();
    _exit.dispose();
    _title.dispose();
    super.dispose();
  }

  // ---------- real recording ----------

  Future<void> _startRecording() async {
    try {
      // Asks for the microphone permission the first time.
      if (!await _recorder.hasPermission()) {
        if (!mounted) return;
        setState(() {
          _recording = false;
          _error = 'Microphone access is off. Turn it on for Verbal in your '
              'phone Settings, then tap the retry button.';
        });
        _pauseIcon.forward();
        return;
      }

      final Directory dir = await getTemporaryDirectory();
      _path = '${dir.path}/verbal_${DateTime.now().millisecondsSinceEpoch}.m4a';

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: _bitRate,
          sampleRate: _sampleRate,
          numChannels: 1,
        ),
        path: _path!,
      );

      // Real microphone level. current is in dB: about -60 (quiet) to 0 (loud).
      await _ampSub?.cancel();
      _ampSub = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 70))
          .listen((Amplitude a) {
        _micLevel = ((a.current + 60) / 60).clamp(0.05, 1.0);
      });

      if (!mounted) return;
      setState(() => _ready = true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _recording = false;
        _error = 'Could not start recording. Tap the retry button to try '
            'again.';
      });
      _pauseIcon.forward();
    }
  }

  void _onTick(Timer t) {
    if (!mounted) return;
    setState(() {
      final bool live = _ready && _recording;
      final double target = live ? _micLevel : 0.03;
      // Smooth towards the target so pausing flattens the wave gracefully.
      _level += (target - _level) * (live ? 0.6 : 0.25);

      _levels.removeAt(0);
      _levels.add(_level);

      if (live) _elapsed += _tick;
    });
  }

  /// Estimated size of the file so far (bytes).
  int get _estimatedBytes => (_elapsed.inMilliseconds * _bitRate / 8000).round();

  // ---------- actions ----------

  Future<void> _togglePause() async {
    if (!_ready || _saving || _retrying) return;
    final bool resume = !_recording;
    setState(() => _recording = resume);
    if (resume) {
      _pauseIcon.reverse();
      await _recorder.resume();
    } else {
      _pauseIcon.forward();
      await _recorder.pause();
    }
  }

  /// Stops the recorder and deletes the current file (if any).
  Future<void> _discard() async {
    await _ampSub?.cancel();
    _ampSub = null;
    try {
      await _recorder.stop();
    } catch (_) {}
    final String? p = _path;
    if (p != null) {
      try {
        final File f = File(p);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    _path = null;
  }

  /// Retry: throw away the current take and start a fresh recording.
  /// Also used to try again after an error (e.g. permission was denied).
  Future<void> _retry() async {
    if (_saving || _retrying) return;

    // Only ask when real audio would be lost.
    if (_ready && _elapsed.inSeconds >= 2) {
      final bool wasRecording = _recording;
      if (wasRecording) await _togglePause();
      if (!mounted) return;

      final bool? restart = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (context) => const _ConfirmSheet(
          title: 'Start over?',
          message: 'The current recording will be deleted and a new one '
              'will begin.',
          confirmLabel: 'Start over',
          cancelLabel: 'Keep recording',
        ),
      );
      if (!mounted) return;
      if (restart != true) {
        if (wasRecording) await _togglePause();
        return;
      }
    }

    setState(() => _retrying = true);
    await _discard();
    if (!mounted) return;

    setState(() {
      _ready = false;
      _recording = true;
      _error = null;
      _elapsed = Duration.zero;
      _micLevel = 0.05;
      _level = 0;
      for (int i = 0; i < _levels.length; i++) {
        _levels[i] = 0.05;
      }
    });
    _pauseIcon.reverse(); // back to the "pause" icon

    await _startRecording();
    if (!mounted) return;
    setState(() => _retrying = false);
  }

  /// Import button: leave the recorder and open the import page.
  Future<void> _import() async {
    if (_saving || _retrying) return;

    // Only ask when real audio would be lost.
    if (_ready && _elapsed.inSeconds >= 2) {
      final bool wasRecording = _recording;
      if (wasRecording) await _togglePause();
      if (!mounted) return;

      final bool? leave = await showModalBottomSheet<bool>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (context) => const _ConfirmSheet(
          title: 'Import instead?',
          message: "Your current recording hasn't been saved and will be "
              'discarded if you continue.',
          confirmLabel: 'Discard and import',
          cancelLabel: 'Keep recording',
        ),
      );
      if (!mounted) return;
      if (leave != true) {
        if (wasRecording) await _togglePause();
        return;
      }
    }

    await _discard();
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, RecordPage.importRoute);
  }

  Future<void> _stopAndSave() async {
    if (_saving || _retrying || !_ready) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _recording = false;
      _saving = true;
    });
    _pauseIcon.forward();

    // Stops the recorder and returns the path of the finished file.
    final String? finalPath = await _recorder.stop();
    await _ampSub?.cancel();
    _ampSub = null;

    final File? file = finalPath == null ? null : File(finalPath);
    if (file == null || !await file.exists() || await file.length() == 0) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'The recording could not be saved. Tap the retry button to '
            'record again.';
      });
      return;
    }

    if (!mounted) return;
    setState(() => _saved = true);
    await Future<void>.delayed(const Duration(milliseconds: 650));
    if (!mounted) return;

    await _exit.forward();
    if (!mounted) return;
    // Add the recording to the shared queue. It copies the file into the app
    // folder, deletes the temporary original and starts uploading.
    final String title =
        _title.text.trim().isEmpty ? 'Untitled' : _title.text.trim();
    try {
      await TranscriptQueue.instance.add(
        path: finalPath!,
        title: title,
        deleteSource: true,
      );
    } catch (_) {
      if (!mounted) return;
      _exit.reverse();
      setState(() {
        _saving = false;
        _saved = false;
        _error = 'The recording was saved but could not be added to the '
            'queue. Please try again.';
      });
      return;
    }
    if (!mounted) return;

    Navigator.pushReplacementNamed(context, RecordPage.nextRoute);
  }

  Future<void> _close() async {
    if (_saving || _retrying) return;
    if (_elapsed.inSeconds < 2) {
      await _discard();
      if (mounted) Navigator.pop(context);
      return;
    }
    final bool wasRecording = _recording;
    if (wasRecording) await _togglePause();

    final bool? discard = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => const _ConfirmSheet(
        title: 'Discard this recording?',
        message: "The audio and live transcript won't be saved.",
        confirmLabel: 'Discard',
        cancelLabel: 'Keep recording',
      ),
    );
    if (!mounted) return;
    if (discard == true) {
      await _discard();
      if (mounted) Navigator.pop(context);
    } else if (wasRecording) {
      await _togglePause();
    }
  }

  // ---------- helpers ----------

  String _format(Duration d) {
    final int h = d.inHours;
    final String m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final String s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final double p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 22), child: child),
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      resizeToAvoidBottomInset: true,
      body: AnimatedBuilder(
        animation: Listenable.merge([_intro, _loop, _pauseIcon, _exit]),
        builder: (context, _) {
          return Opacity(
            opacity: 1 - _exit.value,
            child: SafeArea(
              child: Column(
                children: [
                  _enter(0.0, _topBar()),
                  Expanded(
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _enter(0.06, _titleField()),
                          const SizedBox(height: 12),
                          _enter(0.12, _chips()),
                          const SizedBox(height: 28),
                          _enter(0.18, _timerBlock()),
                          const SizedBox(height: 14),
                          _enter(0.24, _waveform()),
                          const SizedBox(height: 14),
                          _enter(0.32, _transcriptCard()),
                        ],
                      ),
                    ),
                  ),
                  _enter(0.40, _controls()),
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
    final double pulse = 0.5 + 0.5 * math.sin(_loop.value * 2 * math.pi);
    final Color dot = _recording ? _C.error : _C.muted;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _RoundButton(
            icon: Icons.close,
            label: 'Close recording',
            onTap: _close,
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: (_recording ? _C.accent : _C.muted).withOpacity(0.16),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Opacity(
                  opacity: _recording ? 0.35 + 0.65 * pulse : 1,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: dot,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: Text(
                    _saving
                        ? 'Saving'
                        : _recording
                            ? 'Recording'
                            : 'Paused',
                    key: ValueKey<String>(
                        _saving ? 's' : (_recording ? 'r' : 'p')),
                    style: TextStyle(
                      fontSize: 12,
                      color: _recording ? _C.accent : _C.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          _RoundButton(
            icon: Icons.file_upload_outlined,
            label: 'Import audio',
            onTap: _import,
          ),
        ],
      ),
    );
  }

  Widget _titleField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Recording title',
            style: TextStyle(fontSize: 12, color: _C.muted)),
        TextField(
          controller: _title,
          cursorColor: _C.accent,
          style: const TextStyle(
            fontFamily: 'Newsreader',
            fontFamilyFallback: ['Georgia', 'serif'],
            fontSize: 26,
            color: _C.text,
          ),
          decoration: const InputDecoration(
            isDense: true,
            contentPadding: EdgeInsets.fromLTRB(0, 4, 0, 10),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: _C.divider),
            ),
            focusedBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: _C.accent2, width: 1.5),
            ),
          ),
        ),
      ],
    );
  }

  Widget _chips() {
    final bool good = _level > 0.15 || !_recording;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        const _InfoChip(
          icon: Icons.language,
          label: 'Language auto-detected',
        ),
        _InfoChip(
          icon: Icons.mic_none,
          label: !_ready
              ? (_error != null ? 'Mic · Unavailable' : 'Mic · Starting')
              : _recording
                  ? (good ? 'Mic · Good level' : 'Mic · Low level')
                  : 'Mic · Paused',
          dotColor: !_ready
              ? (_error != null ? _C.error : _C.muted)
              : _recording
                  ? (good ? _C.accent : _C.sand)
                  : _C.muted,
        ),
        if (_ready)
          _InfoChip(
            icon: Icons.sd_storage_outlined,
            label: '${(_estimatedBytes / 1048576).toStringAsFixed(1)} MB'
                '${_estimatedBytes > _freeLimitBytes * 0.9 ? ' · near upload limit' : ''}',
            dotColor:
                _estimatedBytes > _freeLimitBytes * 0.9 ? _C.sand : null,
          ),
      ],
    );
  }

  Widget _timerBlock() {
    return Center(
      child: Column(
        children: [
          AnimatedOpacity(
            duration: const Duration(milliseconds: 250),
            opacity: _recording ? 1 : 0.55,
            child: Text(
              _format(_elapsed),
              style: const TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 60,
                height: 1,
                color: _C.text,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Saved on this device · transcribed after you stop',
            style: TextStyle(fontSize: 12, color: _C.muted),
          ),
        ],
      ),
    );
  }

  Widget _waveform() {
    return SizedBox(
      height: 150,
      child: CustomPaint(
        size: const Size(double.infinity, 150),
        painter: _WavePainter(
          levels: List<double>.from(_levels),
          active: _recording,
        ),
      ),
    );
  }

  Widget _transcriptCard() {
    final bool hasError = _error != null;
    final Color tone = hasError ? _C.error : _C.accent;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: hasError ? _C.error : _C.divider),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tone.withOpacity(0.16),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              hasError ? Icons.mic_off : Icons.auto_awesome,
              size: 18,
              color: tone,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 250),
              child: Column(
                key: ValueKey<String>(_error ?? 'info'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    hasError ? 'Recording unavailable' : 'Transcript after you stop',
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hasError
                        ? _error!
                        : 'Verbal transcribes the finished recording, with '
                            'timestamps, so you can focus on the conversation. '
                            'Made a mistake? Tap the retry button to start '
                            'over.',
                    style: const TextStyle(
                        fontSize: 13, height: 1.45, color: _C.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _controls() {
    final double ripple = _loop.value;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        color: _C.bg,
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _RoundButton(
                icon: Icons.refresh_rounded,
                label: 'Retry recording',
                size: 56,
                onTap: _retry,
              ),
              const SizedBox(width: 28),
              SizedBox(
                width: 96,
                height: 96,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Ripple only while recording.
                    if (_recording)
                      Opacity(
                        opacity: (1 - ripple) * 0.35,
                        child: Container(
                          width: 72 + ripple * 24,
                          height: 72 + ripple * 24,
                          decoration: const BoxDecoration(
                            color: _C.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    _Pressable(
                      onTap: (_saving || _retrying) ? () {} : _togglePause,
                      child: Semantics(
                        button: true,
                        label: _recording
                            ? 'Pause recording'
                            : 'Resume recording',
                        child: Container(
                          width: 72,
                          height: 72,
                          decoration: const BoxDecoration(
                            color: _C.text,
                            shape: BoxShape.circle,
                          ),
                          child: Center(
                            child: AnimatedIcon(
                              icon: AnimatedIcons.pause_play,
                              progress: _pauseIcon,
                              size: 30,
                              color: _C.bg,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 28),
              _RoundButton(
                icon: Icons.stop_rounded,
                iconColor: _C.error,
                label: 'Stop and save',
                size: 56,
                onTap: _stopAndSave,
              ),
            ],
          ),
          const SizedBox(height: 14),
          _saveButton(),
        ],
      ),
    );
  }

  Widget _saveButton() {
    return _Pressable(
      onTap: _stopAndSave,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        height: 52,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        decoration: BoxDecoration(
          color: _saved ? _C.accent : _C.text,
          borderRadius: BorderRadius.circular(26),
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          transitionBuilder: (child, anim) => ScaleTransition(
            scale: anim,
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: _saved
              ? const Center(
                  key: ValueKey('done'),
                  child: Icon(Icons.check, size: 24, color: _C.bg),
                )
              : _saving
                  ? const Center(
                      key: ValueKey('saving'),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.4,
                          color: _C.bg,
                        ),
                      ),
                    )
                  : const Row(
                      key: ValueKey('label'),
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Save recording',
                          style: TextStyle(
                            color: _C.bg,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Icon(Icons.arrow_forward, size: 20, color: _C.bg),
                      ],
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
        scale: _down ? 0.94 : 1,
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
  final double size;
  final Color iconColor;

  const _RoundButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.size = 44,
    this.iconColor = _C.text,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: _Pressable(
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: _C.card,
            shape: BoxShape.circle,
            border: Border.all(color: _C.divider),
          ),
          child: Icon(icon, size: 22, color: iconColor),
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? dotColor;
  const _InfoChip({required this.icon, required this.label, this.dotColor});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(17),
        border: Border.all(color: _C.divider),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: _C.textSecondary),
          const SizedBox(width: 6),
          Text(label,
              style: const TextStyle(fontSize: 13, color: _C.textSecondary)),
          if (dotColor != null) ...[
            const SizedBox(width: 8),
            AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
          ],
        ],
      ),
    );
  }
}

/// Bottom sheet used for discard / start over / import confirmations.
/// Pops `true` for the destructive action and `false` for keep recording.
class _ConfirmSheet extends StatelessWidget {
  final String title;
  final String message;
  final String confirmLabel;
  final String cancelLabel;

  const _ConfirmSheet({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.cancelLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _C.divider),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 26,
              height: 1.15,
              color: _C.text,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: const TextStyle(color: _C.textSecondary),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: _C.error,
                foregroundColor: _C.bg,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
              child: Text(confirmLabel,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 15)),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context, false),
              style: OutlinedButton.styleFrom(
                foregroundColor: _C.text,
                side: const BorderSide(color: _C.divider),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
              child: Text(cancelLabel, style: const TextStyle(fontSize: 15)),
            ),
          ),
        ],
      ),
    );
  }
}

/// Scrolling bar waveform. Newest level is on the right; bars near the
/// right edge are brightest.
class _WavePainter extends CustomPainter {
  final List<double> levels;
  final bool active;
  const _WavePainter({required this.levels, required this.active});

  @override
  void paint(Canvas canvas, Size size) {
    final int n = levels.length;
    final double slot = size.width / n;
    final double barW = math.min(5.0, slot * 0.55);
    final double mid = size.height / 2;

    for (int i = 0; i < n; i++) {
      final double lvl = levels[i].clamp(0.03, 1.0);
      final double h = math.max(6.0, lvl * size.height);
      final double x = slot * i + slot / 2;
      final double recency = (i + 1) / n; // 0..1, newest brightest

      final Paint paint = Paint()
        ..color = Color.lerp(
          _C.divider,
          _C.accent,
          active ? (0.25 + 0.75 * recency) : (0.15 + 0.35 * recency),
        )!;

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, mid), width: barW, height: h),
          Radius.circular(barW / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter old) => true;
}