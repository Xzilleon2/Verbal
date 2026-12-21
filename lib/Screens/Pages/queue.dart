import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:verbal/Screens/Pages/Cards/daily_limit_card.dart';
import 'package:verbal/Services/transcription_queue.dart';

/// Verbal processing queue screen, connected to the real [TranscriptQueue].
///
/// What is real:
/// - Jobs come from [TranscriptQueue.instance]: files added from the Record or Import
///   page upload to the speech-to-text API one at a time.
/// - Upload progress, status changes, failures and finished transcripts all
///   update this page live. Jobs survive an app restart.
/// - Cancel / Remove cancel a running request and delete the job's files.
/// - Retry re-queues a failed job. "Pause all" stops new jobs and cancels a
///   running upload (it goes back to waiting).
///
/// Animations: staggered entrance, animated filter chips and list switching,
/// gliding progress bars, morphing row icons, rows that collapse on remove,
/// and a pop when a job finishes.
///
/// Also:
/// - Search box: filters by title, language or error text.
/// - Sort: newest first / oldest first (tap the sort pill). Only changes the
///   order shown; jobs still upload oldest-first.
/// - Delete: every finished transcript has a trash button (with confirmation)
///   that deletes its transcript and audio copy. Failed jobs
///   have Remove and running ones have Cancel.
///
/// Opening a finished job passes `{'title': ..., 'jobId': ...}` to the
/// transcript route. There, load the data with
/// `TranscriptQueue.instance.loadTranscript(jobId)`.
class QueuePage extends StatefulWidget {
  const QueuePage({super.key});

  static const String addRoute = '/import';
  static const String progressRoute = '/processing';
  static const String transcriptRoute = '/transcript';

  @override
  State<QueuePage> createState() => _QueuePageState();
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

enum _Filter { all, active, completed, failed }

class _QueuePageState extends State<QueuePage> with TickerProviderStateMixin {
  late final AnimationController _intro;
  late final AnimationController _loop;
  final TranscriptQueue _queue = TranscriptQueue.instance;

  _Filter _filter = _Filter.all;
  bool _newestFirst = true;
  final TextEditingController _search = TextEditingController();
  final Set<String> _removing = {};

  String get _q => _search.text.trim().toLowerCase();

  bool _match(QueueTranscript j) {
    final q = _q;
    if (q.isEmpty) return true;
    return j.title.toLowerCase().contains(q) ||
        (j.language ?? '').toLowerCase().contains(q) ||
        (j.error ?? '').toLowerCase().contains(q);
  }

  DateTime _time(QueueTranscript j) => j.status == TranscriptStatus.done
      ? (j.finishedAt ?? j.createdAt)
      : j.createdAt;

  List<QueueTranscript> _prep(Iterable<QueueTranscript> src) {
    final list = src.where(_match).toList();
    list.sort((a, b) => _newestFirst
        ? _time(b).compareTo(_time(a))
        : _time(a).compareTo(_time(b)));
    return list;
  }

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..forward();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    )..repeat();
    _queue.ensureLoaded();
  }

  @override
  void dispose() {
    _intro.dispose();
    _loop.dispose();
    _search.dispose();
    super.dispose();
  }

  // ---------- actions ----------

  Future<void> _remove(QueueTranscript j) async {
    setState(() => _removing.add(j.id));
    await Future<void>.delayed(const Duration(milliseconds: 380));
    await _queue.remove(j);
    if (mounted) setState(() => _removing.remove(j.id));
  }

  Future<void> _confirmDelete(QueueTranscript j) async {
    final bool? ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _ConfirmSheet(
        title: 'Delete this transcript?',
        message: '"${j.title}" and its audio will be permanently deleted '
            'from this device.',
        confirm: 'Delete',
        keep: 'Keep it',
      ),
    );
    if (ok == true && mounted) _remove(j);
  }

  Future<void> _confirmCancel(QueueTranscript j) async {
    // Cancelling a job that is already uploading or transcribing wastes the
    // work done so far, so ask first.
    if (j.status == TranscriptStatus.waiting) {
      _remove(j);
      return;
    }
    final bool? ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => const _ConfirmSheet(
        title: 'Cancel this file?',
        message: 'Progress so far will be lost and the file is removed from '
            'the queue.',
        confirm: 'Cancel and remove',
        keep: 'Keep going',
      ),
    );
    if (ok == true && mounted) _remove(j);
  }

  // ---------- helpers ----------

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final double p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 20), child: child),
    );
  }

  String _mb(num bytes) => (bytes / 1048576).toStringAsFixed(1);

  String _duration(double? sec) {
    if (sec == null || sec <= 0) return '';
    final int t = sec.round();
    final int h = t ~/ 3600;
    final int m = (t % 3600) ~/ 60;
    final int s = t % 60;
    if (h > 0) return '$h h ${m.toString().padLeft(2, '0')} min';
    if (m > 0) return '$m min';
    return '$s s';
  }

  String _ago(DateTime t) {
    final Duration d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  String _language(String? l) {
    if (l == null || l.isEmpty) return '';
    return l[0].toUpperCase() + l.substring(1);
  }

  String _detail(QueueTranscript j) {
    switch (j.status) {
      case TranscriptStatus.uploading:
        return 'Uploading · ${_mb(j.sizeBytes * j.progress)} of ${_mb(j.sizeBytes)} MB';
      case TranscriptStatus.transcribing:
        return 'Transcribing speech';
      case TranscriptStatus.waiting:
        return _queue.paused
            ? 'Paused · ${_mb(j.sizeBytes)} MB'
            : 'Waiting · ${_mb(j.sizeBytes)} MB';
      case TranscriptStatus.done:
        final parts = <String>[
          _duration(j.durationSec),
          _language(j.language),
          'finished ${_ago(j.finishedAt ?? j.createdAt)}',
        ].where((s) => s.isNotEmpty);
        return parts.join(' · ');
      case TranscriptStatus.failed:
        return j.error ?? 'Something went wrong.';
    }
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _intro,
          builder: (context, _) {
            return Column(
              children: [
                _enter(0.0, _header()),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                    physics: const BouncingScrollPhysics(),
                    children: [
                      _enter(
                        0.06,
                        const Padding(
                          padding: EdgeInsets.fromLTRB(0, 6, 0, 14),
                          child: Text(
                            'Queue',
                            style: TextStyle(
                              fontFamily: 'Newsreader',
                              fontFamilyFallback: ['Georgia', 'serif'],
                              fontSize: 34,
                              height: 1.1,
                              letterSpacing: -0.3,
                              color: _C.text,
                            ),
                          ),
                        ),
                      ),
                      // Warns when the daily upload limit is close or reached.
                      _enter(0.07, const DailyLimitCard(banner: true)),
                      _enter(0.09, _searchField()),
                      const SizedBox(height: 12),
                      // Rebuilds whenever the queue changes.
                      ListenableBuilder(
                        listenable: _queue,
                        builder: (context, _) => Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _enter(0.12, _chips()),
                            _enter(0.16, _toolsRow()),
                            _enter(0.2, _body()),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _circleButton(
            icon: Icons.arrow_back_ios_new,
            label: 'Back',
            onTap: () => Navigator.maybePop(context),
          ),
          _circleButton(
            icon: Icons.add,
            label: 'Add files',
            onTap: () => Navigator.pushNamed(context, QueuePage.addRoute),
          ),
        ],
      ),
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    double size = 44,
    double iconSize = 18,
  }) {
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
          child: Icon(icon, size: iconSize, color: _C.text),
        ),
      ),
    );
  }

  Widget _chips() {
    Widget chip(_Filter f, String label) {
      final bool on = _filter == f;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: _Pressable(
          onTap: () => setState(() => _filter = f),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? Colors.transparent : _C.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: on ? _C.accent2 : _C.divider),
            ),
            child: AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 250),
              style: TextStyle(
                fontSize: 13,
                color: on ? _C.accent : _C.textSecondary,
              ),
              child: Text(label),
            ),
          ),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      child: Row(
        children: [
          chip(_Filter.all, 'All'),
          chip(_Filter.active, 'Active · ${_queue.active.where(_match).length}'),
          chip(_Filter.completed,
              'Completed · ${_queue.completed.where(_match).length}'),
          chip(_Filter.failed, 'Failed · ${_queue.failed.where(_match).length}'),
        ],
      ),
    );
  }

  Widget _searchField() {
    return Container(
      height: 48,
      padding: const EdgeInsets.only(left: 16, right: 4),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _C.divider),
      ),
      child: Row(
        children: [
          const Icon(Icons.search, size: 20, color: _C.muted),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              cursorColor: _C.accent,
              style: const TextStyle(color: _C.text, fontSize: 15),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'Search the queue',
                hintStyle: TextStyle(color: _C.muted),
              ),
            ),
          ),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
            child: _search.text.isEmpty
                ? const SizedBox(key: ValueKey('none'), width: 40, height: 40)
                : Semantics(
                    key: const ValueKey('clear'),
                    button: true,
                    label: 'Clear search',
                    child: _Pressable(
                      onTap: () => setState(_search.clear),
                      child: const SizedBox(
                        width: 40,
                        height: 40,
                        child: Icon(Icons.close, size: 18, color: _C.muted),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _toolsRow() {
    final int shown = _prep(_queue.transcripts).length;
    final int total = _queue.transcripts.length;
    final String count = _q.isEmpty
        ? '$total ${total == 1 ? 'item' : 'items'}'
        : '$shown of $total';
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: Text(count,
                key: ValueKey(count),
                style: const TextStyle(fontSize: 12, color: _C.muted)),
          ),
          _Pressable(
            onTap: () => setState(() => _newestFirst = !_newestFirst),
            child: Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _C.divider),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedRotation(
                    turns: _newestFirst ? 0 : 0.5,
                    duration: const Duration(milliseconds: 250),
                    curve: Curves.easeOutCubic,
                    child: const Icon(Icons.arrow_downward,
                        size: 15, color: _C.accent),
                  ),
                  const SizedBox(width: 6),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    child: Text(
                      _newestFirst ? 'Newest first' : 'Oldest first',
                      key: ValueKey(_newestFirst),
                      style: const TextStyle(
                          fontSize: 13, color: _C.textSecondary),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.03),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        children: [
          ...previous.map((w) => Positioned(top: 0, left: 0, right: 0, child: w)),
          if (current != null) current,
        ],
      ),
      child: _content(key: ValueKey<String>('${_filter.name}-$_newestFirst')),
    );
  }

  Widget _content({required Key key}) {
    final bool showAct = _filter == _Filter.all || _filter == _Filter.active;
    final bool showDone = _filter == _Filter.all || _filter == _Filter.completed;
    final bool showFail = _filter == _Filter.all || _filter == _Filter.failed;

    final allActive = _queue.active; // for the batch card (ignores search)
    final active = _prep(_queue.active);
    final completed = _prep(_queue.completed);
    final failed = _prep(_queue.failed);

    final List<Widget> out = [];
    int order = 0;

    if (!_queue.loaded) {
      out.add(const Padding(
        padding: EdgeInsets.only(top: 56),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2, color: _C.accent),
          ),
        ),
      ));
      return Column(key: key, children: out);
    }

    if (showAct && active.isNotEmpty) {
      if (allActive.length >= 2 || _queue.paused) {
        out.add(_Appear(
          key: const ValueKey('batch'),
          delay: Duration(milliseconds: 60 * order++),
          visible: true,
          child: Padding(
            padding: const EdgeInsets.only(top: 16),
            child: _batchCard(allActive),
          ),
        ));
      }
      out.add(_sectionTitle('In progress'));
      for (final QueueTranscript j in active) {
        out.add(_Appear(
          key: ValueKey('job-${j.id}'),
          delay: Duration(milliseconds: 60 * order++),
          visible: !_removing.contains(j.id),
          child: _activeRow(j),
        ));
      }
    }

    if (showDone && completed.isNotEmpty) {
      out.add(_sectionTitle('Completed'));
      for (final QueueTranscript j in completed) {
        out.add(_Appear(
          key: ValueKey('job-${j.id}'),
          delay: Duration(milliseconds: 60 * order++),
          visible: !_removing.contains(j.id),
          child: _completedRow(j),
        ));
      }
    }

    if (showFail && failed.isNotEmpty) {
      out.add(_sectionTitle('Needs attention'));
      for (final QueueTranscript j in failed) {
        out.add(_Appear(
          key: ValueKey('job-${j.id}'),
          delay: Duration(milliseconds: 60 * order++),
          visible: !_removing.contains(j.id),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _failedCard(j),
          ),
        ));
      }
    }

    if (out.isEmpty) {
      out.add(_Appear(
        key: const ValueKey('empty'),
        delay: Duration.zero,
        visible: true,
        child: Padding(
          padding: const EdgeInsets.only(top: 56),
          child: Center(
            child: Column(
              children: [
                const Icon(Icons.inbox_outlined, size: 36, color: _C.muted),
                const SizedBox(height: 10),
                Text(
                  _q.isNotEmpty
                      ? 'No results for "${_search.text.trim()}"'
                      : _filter == _Filter.all
                          ? 'Your queue is empty.\nRecord or import a file to start.'
                          : 'Nothing here right now',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _C.textSecondary, height: 1.4),
                ),
              ],
            ),
          ),
        ),
      ));
    }

    return Column(
      key: key,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: out,
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 6),
      child: Text(
        title,
        style: const TextStyle(
          fontFamily: 'Newsreader',
          fontFamilyFallback: ['Georgia', 'serif'],
          fontSize: 21,
          color: _C.text,
        ),
      ),
    );
  }

  Widget _batchCard(List<QueueTranscript> active) {
    double sum = 0;
    for (final QueueTranscript j in active) {
      switch (j.status) {
        case TranscriptStatus.transcribing:
          sum += 1;
          break;
        case TranscriptStatus.uploading:
          sum += j.progress;
          break;
        default:
          break;
      }
    }
    final double frac = sum / active.length;
    final bool paused = _queue.paused;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Batch upload',
                        style: TextStyle(
                            fontWeight: FontWeight.w500, color: _C.text)),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 250),
                      child: Text(
                        '${active.length} files in the queue',
                        key: ValueKey<int>(active.length),
                        style: const TextStyle(fontSize: 12, color: _C.muted),
                      ),
                    ),
                  ],
                ),
              ),
              _Pressable(
                onTap: paused ? _queue.resumeAll : _queue.pauseAll,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: paused ? Colors.transparent : _C.card,
                    borderRadius: BorderRadius.circular(20),
                    border:
                        Border.all(color: paused ? _C.accent2 : _C.divider),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 200),
                        transitionBuilder: (c, a) =>
                            ScaleTransition(scale: a, child: c),
                        child: Icon(
                          paused ? Icons.play_arrow : Icons.pause,
                          key: ValueKey<bool>(paused),
                          size: 16,
                          color: paused ? _C.accent : _C.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        paused ? 'Resume all' : 'Pause all',
                        style: TextStyle(
                          fontSize: 13,
                          color: paused ? _C.accent : _C.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _Bar(value: frac),
        ],
      ),
    );
  }

  Widget _iconBox(QueueTranscript j) {
    Widget icon;
    switch (j.status) {
      case TranscriptStatus.transcribing:
        icon = _Spinner(key: const ValueKey('spin'), t: _loop);
        break;
      case TranscriptStatus.uploading:
        icon = _Spinner(key: const ValueKey('up'), t: _loop, arrow: true);
        break;
      case TranscriptStatus.waiting:
        icon = Icon(
          _queue.paused ? Icons.pause : Icons.schedule,
          key: ValueKey<bool>(_queue.paused),
          size: 20,
          color: _C.muted,
        );
        break;
      case TranscriptStatus.done:
        icon = const Icon(Icons.check,
            key: ValueKey('done'), size: 20, color: _C.accent);
        break;
      case TranscriptStatus.failed:
        icon = const Icon(Icons.error_outline,
            key: ValueKey('fail'), size: 20, color: _C.error);
        break;
    }
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: _C.secondaryBg,
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 300),
        transitionBuilder: (child, anim) => ScaleTransition(
          scale: CurvedAnimation(parent: anim, curve: Curves.easeOutBack),
          child: FadeTransition(opacity: anim, child: child),
        ),
        child: icon,
      ),
    );
  }

  Widget _activeRow(QueueTranscript j) {
    final bool uploading = j.status == TranscriptStatus.uploading;
    final bool transcribing = j.status == TranscriptStatus.transcribing;
    final bool running = uploading || transcribing;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _C.divider)),
      ),
      child: Row(
        children: [
          _iconBox(j),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(j.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text)),
                const SizedBox(height: 2),
                Text(_detail(j),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _C.muted)),
                AnimatedSize(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut,
                  alignment: Alignment.topCenter,
                  child: running
                      ? Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: transcribing
                              // The server gives no percentage while it
                              // transcribes, so show a moving bar.
                              ? _SweepBar(t: _loop)
                              : _Bar(value: j.progress),
                        )
                      : const SizedBox(width: double.infinity),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (running) ...[
            _circleButton(
              icon: Icons.chevron_right,
              label: 'View progress',
              size: 40,
              iconSize: 18,
              onTap: () => Navigator.pushNamed(
                context,
                QueuePage.progressRoute,
                arguments: {'title': j.title, 'jobId': j.id},
              ),
            ),
            const SizedBox(width: 8),
          ],
          _circleButton(
            icon: Icons.close,
            label: 'Cancel',
            size: 40,
            iconSize: 16,
            onTap: () => _confirmCancel(j),
          ),
        ],
      ),
    );
  }

  Widget _completedRow(QueueTranscript j) {
    return _Pressable(
      onTap: () => Navigator.pushNamed(
        context,
        QueuePage.transcriptRoute,
        arguments: {'title': j.title, 'jobId': j.id},
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: _C.divider)),
        ),
        child: Row(
          children: [
            _iconBox(j),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(j.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.w500, color: _C.text)),
                  const SizedBox(height: 2),
                  Text(_detail(j),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: _C.muted)),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _C.accent.withOpacity(0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text('Open',
                  style: TextStyle(fontSize: 12, color: _C.accent)),
            ),
            const SizedBox(width: 6),
            _circleButton(
              icon: Icons.delete_outline,
              label: 'Delete transcript',
              size: 40,
              iconSize: 18,
              onTap: () => _confirmDelete(j),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failedCard(QueueTranscript j) {
    final bool canRetry = !(j.error ?? '').contains('no longer on this device');
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.error),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.warning_amber_rounded,
                    size: 20, color: _C.error),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(j.title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w500, color: _C.text)),
                    const SizedBox(height: 2),
                    Text(_detail(j),
                        style:
                            const TextStyle(fontSize: 12, color: _C.error)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (canRetry) ...[
                Expanded(
                  child: _Pressable(
                    onTap: () => _queue.retry(j),
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: _C.error),
                      ),
                      child: const Text('Retry',
                          style: TextStyle(fontSize: 13, color: _C.error)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: _Pressable(
                  onTap: () => _remove(j),
                  child: Container(
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: _C.card,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: _C.divider),
                    ),
                    child: const Text('Remove',
                        style:
                            TextStyle(fontSize: 13, color: _C.textSecondary)),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------- widgets ----------

/// Fades + slides a row in after [delay]; collapses it when [visible] = false.
class _Appear extends StatefulWidget {
  final Widget child;
  final Duration delay;
  final bool visible;
  const _Appear({
    super.key,
    required this.child,
    required this.delay,
    required this.visible,
  });

  @override
  State<_Appear> createState() => _AppearState();
}

class _AppearState extends State<_Appear> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 380),
  );
  Timer? _delay;

  @override
  void initState() {
    super.initState();
    _delay = Timer(widget.delay, () {
      if (mounted && widget.visible) _c.forward();
    });
  }

  @override
  void didUpdateWidget(covariant _Appear old) {
    super.didUpdateWidget(old);
    if (old.visible && !widget.visible) _c.reverse();
  }

  @override
  void dispose() {
    _delay?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Animation<double> curved =
        CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
    return SizeTransition(
      sizeFactor: curved,
      axisAlignment: -1,
      child: FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.12),
            end: Offset.zero,
          ).animate(curved),
          child: widget.child,
        ),
      ),
    );
  }
}

class _Bar extends StatelessWidget {
  final double value;
  const _Bar({required this.value});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: Container(
        height: 6,
        color: _C.divider,
        alignment: Alignment.centerLeft,
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(end: value.clamp(0.0, 1.0)),
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          builder: (context, v, _) => FractionallySizedBox(
            widthFactor: v,
            child: Container(
              decoration: BoxDecoration(
                color: _C.accent,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Indeterminate bar: a segment that slides back and forth.
class _SweepBar extends StatelessWidget {
  final Animation<double> t;
  const _SweepBar({required this.t});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(3),
      child: Container(
        height: 6,
        color: _C.divider,
        child: AnimatedBuilder(
          animation: t,
          builder: (context, _) {
            final double x = Curves.easeInOut.transform(t.value) * 1.6 - 0.3;
            return FractionallySizedBox(
              alignment: Alignment(x * 2 - 1 + 0.0, 0),
              widthFactor: 0.3,
              child: Container(
                decoration: BoxDecoration(
                  color: _C.accent,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  final Animation<double> t;
  final bool arrow;
  const _Spinner({super.key, required this.t, this.arrow = false});

  @override
  Widget build(BuildContext context) {
    final spinner = AnimatedBuilder(
      animation: t,
      builder: (context, _) => Transform.rotate(
        angle: t.value * 2 * math.pi,
        child: const SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            value: 0.28,
            color: _C.accent,
            backgroundColor: _C.divider,
          ),
        ),
      ),
    );
    if (!arrow) return spinner;
    return Stack(
      alignment: Alignment.center,
      children: [
        spinner,
        const Icon(Icons.arrow_upward, size: 11, color: _C.accent),
      ],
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
        scale: _down ? 0.96 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

class _ConfirmSheet extends StatelessWidget {
  final String title;
  final String message;
  final String confirm;
  final String keep;
  const _ConfirmSheet({
    required this.title,
    required this.message,
    required this.confirm,
    required this.keep,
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
          Text(message, style: const TextStyle(color: _C.textSecondary)),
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
              child: Text(confirm,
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
              child: Text(keep, style: const TextStyle(fontSize: 15)),
            ),
          ),
        ],
      ),
    );
  }
}