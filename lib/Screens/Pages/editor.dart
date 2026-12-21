import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Services/transcription_service.dart';

/// Verbal transcript editor, connected to the real transcript.
///
/// Route arguments: {'jobId': String, 'title': String} (a plain String title
/// also works and opens a demo transcript that is not saved to disk).
///
/// What you can do:
/// - edit the text of every segment directly,
/// - undo / redo (history is captured while you type),
/// - find & replace across the whole transcript,
/// - remove filler words (um, uh, erm, hmm),
/// - Save writes the changes back with `TranscriptQueue.saveTranscript`; leaving with
///   unsaved changes asks what to do.
///
/// Pop result: `true` when the transcript was saved, so the Transcript page can
/// reload. Needs Flutter 3.22+ (PopScope.onPopInvokedWithResult).
///
/// Note: when you change a segment's text its word timings are re-spread evenly
/// across that segment's time range (Whisper's exact word times only fit the
/// original wording). Untouched segments keep their exact timings.
class EditorPage extends StatefulWidget {
  const EditorPage({super.key});

  @override
  State<EditorPage> createState() => _EditorPageState();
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
  static const Color sand = Color(0xFFD6BE8C);
}

class _Seg {
  TSegment source;
  String original;
  final TextEditingController controller;
  final FocusNode focus = FocusNode();
  _Seg(this.source)
      : original = source.text,
        controller = TextEditingController(text: source.text);
}

class _EditorPageState extends State<EditorPage> with TickerProviderStateMixin {
  final TranscriptQueue _queue = TranscriptQueue.instance;

  late final AnimationController _intro;
  final TextEditingController _find = TextEditingController();
  final TextEditingController _repl = TextEditingController();

  final List<_Seg> _segs = [];
  Transcript? _source;
  String _jobId = '';
  String _title = '';
  bool _demo = false;
  bool _loading = true;
  bool _loaded = false;
  String? _error;

  // history
  final List<List<String>> _hist = [];
  int _hi = 0;
  Timer? _debounce;

  // state
  bool _saving = false;
  bool _justSaved = false;
  bool _findOn = false;
  int _focused = -1;
  String? _toast;
  Timer? _toastTimer;
  Timer? _savedTimer;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1100));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _load(ModalRoute.of(context)?.settings.arguments);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _toastTimer?.cancel();
    _savedTimer?.cancel();
    _intro.dispose();
    _find.dispose();
    _repl.dispose();
    for (final s in _segs) {
      s.controller.dispose();
      s.focus.dispose();
    }
    super.dispose();
  }

  // ---------- load ----------

  Future<void> _load(Object? args) async {
    String? jobId;
    if (args is Map) {
      jobId = args['jobId']?.toString();
      _title = '${args['title'] ?? ''}';
    } else if (args is String) {
      _title = args;
    }

    Transcript? t;
    if (jobId == null) {
      _demo = true;
      if (_title.isEmpty) _title = 'Q4 Budget Planning';
      t = Transcript('', 'en', 60, [
        TSegment(0, 20, "Let's start with the Q4 numbers. Um, so marketing spend came in about eight percent under plan.", const []),
        TSegment(20, 45, "That slip helps cash flow, but we still owe the agency the first installment.", const []),
      ]);
    } else {
      _jobId = jobId;
      await _queue.ensureLoaded();
      final job = _queue.byId(jobId);
      if (job != null && _title.isEmpty) _title = job.title;
      t = await _queue.loadTranscript(jobId);
    }

    if (!mounted) return;
    if (t == null) {
      setState(() {
        _loading = false;
        _error = 'This transcript could not be found on this device.';
      });
      _intro.forward();
      return;
    }

    _source = t;
    for (final s in t.segments) {
      final seg = _Seg(s);
      final i = _segs.length;
      seg.focus.addListener(() {
        if (!mounted) return;
        if (seg.focus.hasFocus) {
          setState(() => _focused = i);
        } else if (_focused == i) {
          setState(() => _focused = -1);
        }
      });
      _segs.add(seg);
    }
    _hist.add(_snapshot());
    setState(() => _loading = false);
    _intro.forward();
  }

  // ---------- history ----------

  List<String> _snapshot() => _segs.map((s) => s.controller.text).toList();

  bool get _dirty {
    for (final s in _segs) {
      if (s.controller.text.trim() != s.original.trim()) return true;
    }
    return false;
  }

  bool get _canUndo => _hi > 0;
  bool get _canRedo => _hi < _hist.length - 1;

  void _onChanged() {
    _justSaved = false;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _commit);
    setState(() {});
  }

  void _commit() {
    _debounce?.cancel();
    final snap = _snapshot();
    if (_hist.isNotEmpty && _same(_hist[_hi], snap)) return;
    _hist.removeRange(_hi + 1, _hist.length);
    _hist.add(snap);
    _hi = _hist.length - 1;
    if (mounted) setState(() {});
  }

  bool _same(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _restore(int idx) {
    _hi = idx;
    final snap = _hist[idx];
    for (int i = 0; i < _segs.length; i++) {
      _segs[i].controller.text = snap[i];
    }
    _justSaved = false;
    setState(() {});
  }

  void _undo() {
    _commit();
    if (_canUndo) _restore(_hi - 1);
  }

  void _redo() {
    if (_canRedo) _restore(_hi + 1);
  }

  // ---------- tools ----------

  int get _matches {
    final q = _find.text;
    if (q.isEmpty) return 0;
    final re = RegExp(RegExp.escape(q), caseSensitive: false);
    int n = 0;
    for (final s in _segs) {
      n += re.allMatches(s.controller.text).length;
    }
    return n;
  }

  void _replaceAll() {
    final q = _find.text;
    if (q.isEmpty) return;
    final n = _matches;
    if (n == 0) {
      _showToast('No matches');
      return;
    }
    _commit();
    final re = RegExp(RegExp.escape(q), caseSensitive: false);
    for (final s in _segs) {
      s.controller.text = s.controller.text.replaceAll(re, _repl.text);
    }
    _commit();
    _justSaved = false;
    _showToast('Replaced $n ${n == 1 ? 'match' : 'matches'}');
  }

  void _removeFillers() {
    final re = RegExp(r'\b(?:um+|uh+|erm|hmm+)\b[,.]?\s*', caseSensitive: false);
    int n = 0;
    _commit();
    for (final s in _segs) {
      final t = s.controller.text;
      n += re.allMatches(t).length;
      var out = t.replaceAll(re, '').replaceAll(RegExp(r'\s{2,}'), ' ').trim();
      if (out.isNotEmpty && out != t) {
        out = out[0].toUpperCase() + out.substring(1);
      }
      s.controller.text = out;
    }
    _commit();
    _justSaved = false;
    _showToast(n == 0 ? 'No filler words found' : 'Removed $n filler words');
  }

  void _showToast(String m) {
    setState(() => _toast = m);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 2200), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  // ---------- save ----------

  List<TWord> _rebuild(TSegment old, String text) {
    final parts =
        text.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    final span = (old.end - old.start) / math.max(1, parts.length);
    return [
      for (int k = 0; k < parts.length; k++)
        TWord(parts[k], old.start + k * span, old.start + (k + 1) * span),
    ];
  }

  Future<bool> _save() async {
    if (_saving) return false;
    _commit();
    setState(() => _saving = true);
    try {
      final out = <TSegment>[];
      final kept = <_Seg, TSegment>{};
      for (final s in _segs) {
        final text = s.controller.text.trim();
        if (text.isEmpty) continue; // emptied segments are removed
        final changed = text != s.original.trim();
        final seg = TSegment(
          s.source.start,
          s.source.end,
          text,
          changed ? _rebuild(s.source, text) : s.source.words,
          speaker: s.source.speaker,
        );
        out.add(seg);
        kept[s] = seg;
      }
      final src = _source!;
      final t = Transcript(
          out.map((e) => e.text).join(' '), src.language, src.duration, out);
      if (!_demo) await _queue.saveTranscript(_jobId, t);

      // The saved text is the new baseline.
      _source = t;
      if (!mounted) return true;
      _hist
        ..clear()
        ..add(_snapshot());
      _hi = 0;
      setState(() {
        _saving = false;
        _justSaved = true;
        for (final s in _segs) {
          final seg = kept[s];
          if (seg != null) s.source = seg;
          s.original = s.controller.text.trim();
        }
      });
      _savedTimer?.cancel();
      _savedTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _justSaved = false);
      });
      _showToast(_demo ? 'Demo only: nothing written to disk' : 'Transcript saved');
      return true;
    } catch (e) {
      if (mounted) {
        setState(() => _saving = false);
        _showToast('Could not save: $e');
      }
      return false;
    }
  }

  Future<void> _onBack(bool didPop) async {
    if (didPop) return;
    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: _C.secondaryBg,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Unsaved changes',
                  style: TextStyle(
                      fontFamily: 'Newsreader',
                      fontFamilyFallback: ['Georgia', 'serif'],
                      fontSize: 22,
                      color: _C.text)),
              const SizedBox(height: 6),
              const Text('Save your edits before leaving?',
                  style: TextStyle(color: _C.textSecondary)),
              const SizedBox(height: 16),
              _sheetBtn('Save and close', _C.accent, _C.bg,
                  () => Navigator.pop(c, 'save')),
              const SizedBox(height: 8),
              _sheetBtn('Discard changes', _C.card, _C.error,
                  () => Navigator.pop(c, 'discard')),
              const SizedBox(height: 8),
              _sheetBtn('Keep editing', _C.card, _C.text,
                  () => Navigator.pop(c, 'stay')),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (choice == 'save') {
      if (await _save() && mounted) Navigator.pop(context, true);
    } else if (choice == 'discard') {
      Navigator.pop(context, false);
    }
  }

  Widget _sheetBtn(String label, Color bg, Color fg, VoidCallback onTap) {
    return _Pressable(
      onTap: onTap,
      child: Container(
        height: 50,
        alignment: Alignment.center,
        decoration: BoxDecoration(
            color: bg, borderRadius: BorderRadius.circular(25)),
        child: Text(label,
            style: TextStyle(
                color: fg, fontSize: 15, fontWeight: FontWeight.w600)),
      ),
    );
  }

  // ---------- build ----------

  double _p(double start, [double len = 0.35]) => Curves.easeOutCubic
      .transform(((_intro.value - start) / len).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final p = _p(start);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 18), child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) => _onBack(didPop),
      child: Scaffold(
        backgroundColor: _C.bg,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: AnimatedBuilder(
            animation: _intro,
            builder: (context, _) {
              if (_loading) {
                return const Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: _C.accent),
                  ),
                );
              }
              return Stack(
                children: [
                  Column(
                    children: [
                      _enter(0, _header()),
                      if (_error != null)
                        Expanded(
                          child: Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 32),
                              child: Text(_error!,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                      color: _C.textSecondary, height: 1.4)),
                            ),
                          ),
                        )
                      else ...[
                        _enter(0.1, _toolbar()),
                        _findCard(),
                        Expanded(child: _list()),
                      ],
                    ],
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 16,
                    child: AnimatedSlide(
                      duration: const Duration(milliseconds: 250),
                      curve: Curves.easeOutCubic,
                      offset: _toast == null ? const Offset(0, 1.5) : Offset.zero,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 250),
                        opacity: _toast == null ? 0 : 1,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 12),
                          decoration: BoxDecoration(
                            color: _C.card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: _C.divider),
                          ),
                          child: Text(_toast ?? '',
                              style: const TextStyle(
                                  color: _C.text, fontSize: 13)),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _circle(IconData icon, String label, VoidCallback? onTap) {
    return Semantics(
      button: true,
      label: label,
      child: _Pressable(
        onTap: onTap ?? () {},
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: onTap == null ? 0.35 : 1,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _C.card,
              shape: BoxShape.circle,
              border: Border.all(color: _C.divider),
            ),
            child: Icon(icon, size: 20, color: _C.text),
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final dirty = _dirty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Row(
        children: [
          _circle(Icons.chevron_left, 'Back', () => Navigator.maybePop(context)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontFamily: 'Newsreader',
                        fontFamilyFallback: ['Georgia', 'serif'],
                        fontSize: 22,
                        color: _C.text)),
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 220),
                  child: _saving
                      ? const Text('Saving…',
                          key: ValueKey('s'),
                          style: TextStyle(fontSize: 12, color: _C.muted))
                      : Row(
                          key: ValueKey(dirty ? 'd' : (_justSaved ? 'ok' : 'c')),
                          children: [
                            Icon(
                                dirty
                                    ? Icons.circle
                                    : (_justSaved
                                        ? Icons.check_circle
                                        : Icons.edit_note),
                                size: dirty ? 8 : 14,
                                color: dirty ? _C.sand : _C.accent),
                            const SizedBox(width: 6),
                            Text(
                                dirty
                                    ? 'Unsaved changes'
                                    : (_justSaved ? 'Saved' : 'Tap text to edit'),
                                style: const TextStyle(
                                    fontSize: 12, color: _C.muted)),
                          ],
                        ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_error == null)
            _Pressable(
              onTap: (dirty && !_saving)
                  ? () async {
                      FocusScope.of(context).unfocus();
                      await _save();
                    }
                  : () {},
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                height: 44,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: dirty ? _C.accent : _C.card,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: dirty ? _C.accent : _C.divider),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: _C.bg))
                    : Text('Save',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: dirty ? _C.bg : _C.muted)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _toolbar() {
    Widget chip(IconData icon, String label, VoidCallback? onTap,
        {bool on = false}) {
      return _Pressable(
        onTap: onTap ?? () {},
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 200),
          opacity: onTap == null ? 0.35 : 1,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: on ? _C.accent.withOpacity(0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: on ? _C.accent2 : _C.divider),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: on ? _C.accent : _C.textSecondary),
                const SizedBox(width: 6),
                Text(label,
                    style: TextStyle(
                        fontSize: 13,
                        color: on ? _C.accent : _C.textSecondary)),
              ],
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Row(
        children: [
          chip(Icons.undo, 'Undo', _canUndo || _debounce?.isActive == true ? _undo : null),
          const SizedBox(width: 8),
          chip(Icons.redo, 'Redo', _canRedo ? _redo : null),
          const SizedBox(width: 8),
          chip(Icons.find_replace, 'Find & replace',
              () => setState(() => _findOn = !_findOn),
              on: _findOn),
          const SizedBox(width: 8),
          chip(Icons.cleaning_services_outlined, 'Remove fillers', _removeFillers),
        ],
      ),
    );
  }

  Widget _field(TextEditingController c, String hint) {
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: _C.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _C.divider),
      ),
      child: TextField(
        controller: c,
        onChanged: (_) => setState(() {}),
        style: const TextStyle(color: _C.text, fontSize: 14),
        cursorColor: _C.accent,
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: hint,
          hintStyle: const TextStyle(color: _C.muted),
        ),
      ),
    );
  }

  Widget _findCard() {
    final n = _matches;
    return AnimatedSize(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: _findOn
          ? Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _C.card,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _C.divider),
                ),
                child: Column(
                  children: [
                    _field(_find, 'Find'),
                    const SizedBox(height: 8),
                    _field(_repl, 'Replace with'),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 200),
                          child: Text(
                            _find.text.isEmpty
                                ? ''
                                : '$n ${n == 1 ? 'match' : 'matches'}',
                            key: ValueKey(n),
                            style: const TextStyle(
                                fontSize: 12, color: _C.muted),
                          ),
                        ),
                        const Spacer(),
                        _Pressable(
                          onTap: _replaceAll,
                          child: Container(
                            height: 40,
                            padding:
                                const EdgeInsets.symmetric(horizontal: 18),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: n > 0 ? _C.accent : _C.divider,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text('Replace all',
                                style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: n > 0 ? _C.bg : _C.muted)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          : const SizedBox(width: double.infinity),
    );
  }

  String _fmt(double s) {
    final t = s.floor();
    final h = t ~/ 3600;
    final m = (t % 3600) ~/ 60;
    final ss = t % 60;
    final mm = m.toString().padLeft(2, '0');
    final sec = ss.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$sec' : '$mm:$sec';
  }

  Widget _list() {
    if (_segs.isEmpty) {
      return const Center(
        child: Text('This transcript has no text.',
            style: TextStyle(color: _C.textSecondary)),
      );
    }
    return ListView.builder(
      physics: const BouncingScrollPhysics(),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 90),
      itemCount: _segs.length,
      itemBuilder: (context, i) {
        final s = _segs[i];
        final focused = _focused == i;
        final edited = s.controller.text.trim() != s.original.trim();
        return _enter(
          0.18 + math.min(i, 5) * 0.06,
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              decoration: BoxDecoration(
                color: _C.card,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                    color: focused ? _C.accent : _C.divider,
                    width: focused ? 1.5 : 1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(_fmt(s.source.start),
                          style: const TextStyle(
                              fontSize: 12, color: _C.muted)),
                      const SizedBox(width: 8),
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        child: edited
                            ? const Text('Edited',
                                key: ValueKey('e'),
                                style: TextStyle(
                                    fontSize: 12, color: _C.sand))
                            : const SizedBox(key: ValueKey('n')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  TextField(
                    controller: s.controller,
                    focusNode: s.focus,
                    onChanged: (_) => _onChanged(),
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    cursorColor: _C.accent,
                    style: const TextStyle(
                        fontSize: 15, height: 1.6, color: _C.text),
                    decoration: const InputDecoration(
                      isCollapsed: true,
                      border: InputBorder.none,
                      hintText: 'Empty segments are removed when saved',
                      hintStyle: TextStyle(color: _C.muted),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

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
        scale: _down ? 0.95 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}