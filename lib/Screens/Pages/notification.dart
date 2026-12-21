import 'package:flutter/material.dart';

import 'package:verbal/Services/notification_store.dart';
import 'package:verbal/Services/transcription_queue.dart';

/// Notifications: one card per queue event, built from the real queue.
///
/// - In progress: uploading (with percentage), transcribing and waiting jobs.
///   They update live and disappear from here when they finish.
/// - Ready: finished transcripts. "Open transcript" opens them.
/// - Failed: the reason, with Retry and Remove.
/// - Swipe a finished or failed card left to dismiss it (Undo is offered).
///   The clear button in the header dismisses all of them. Dismissing only
///   hides the notification; transcripts are never deleted from here.
/// - The unread dot on the Home bell clears when you open this page.
/// - If the queue is paused, a banner lets you resume it.
///
/// Routes used: /transcript /processing
/// Register: '/notifications': (_) => const NotificationsPage()
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _Routes {
  static const String transcript = '/transcript';
  static const String processing = '/processing';
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color secondaryBg = Color(0xFF22251F);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

enum _Filter { all, progress, ready, failed }

class _NotificationsPageState extends State<NotificationsPage>
    with SingleTickerProviderStateMixin {
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  final TranscriptQueue _queue = TranscriptQueue.instance;
  final NotificationStore _store = NotificationStore.instance;

  late final AnimationController _intro;
  _Filter _filter = _Filter.all;

  /// Last-seen time from before this visit, so new cards stay highlighted
  /// while the page is open.
  DateTime? _seenBefore;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..forward();
    _queue.addListener(_refresh);
    _store.addListener(_refresh);
    _queue.ensureLoaded();
    _store.ensureLoaded().then((_) {
      if (!mounted) return;
      setState(() => _seenBefore = _store.seenAt);
      _store.markAllRead();
    });
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _queue.removeListener(_refresh);
    _store.removeListener(_refresh);
    _intro.dispose();
    super.dispose();
  }

  // ---------- data ----------

  bool _isRunning(QueueTranscript j) =>
      j.status == TranscriptStatus.uploading || j.status == TranscriptStatus.transcribing;

  /// Running jobs first, then waiting ones (oldest first, the order they start).
  List<QueueTranscript> get _inProgress {
    final list = _queue.active;
    list.sort((a, b) {
      final ra = _isRunning(a) ? 0 : 1;
      final rb = _isRunning(b) ? 0 : 1;
      if (ra != rb) return ra.compareTo(rb);
      return a.createdAt.compareTo(b.createdAt);
    });
    return list;
  }

  List<QueueTranscript> get _terminal => _store.terminal(_queue);
  List<QueueTranscript> get _ready =>
      _terminal.where((j) => j.status == TranscriptStatus.done).toList();
  List<QueueTranscript> get _failed =>
      _terminal.where((j) => j.status == TranscriptStatus.failed).toList();

  String _when(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff <= 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${_months[d.month - 1]} ${d.day}';
  }

  String _ago(DateTime d) {
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return _when(d);
  }

  String _dur(double? sec) {
    if (sec == null || sec <= 0) return '';
    if (sec < 60) return '${sec.round()} sec';
    final int m = (sec / 60).round();
    if (m < 60) return '$m min';
    final int h = m ~/ 60;
    final int r = m % 60;
    return r == 0 ? '$h h' : '$h h $r min';
  }

  String _lang(String? l) =>
      (l == null || l.isEmpty) ? '' : l[0].toUpperCase() + l.substring(1);

  String _size(int bytes) {
    if (bytes <= 0) return '';
    final double mb = bytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(mb >= 10 ? 0 : 1)} MB';
    return '${(bytes / 1024).round()} KB';
  }

  double _p(double start, double end) => Curves.easeOutCubic
      .transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(int index, Widget child) {
    final double start = (index * 0.07).clamp(0.0, 0.6);
    final double p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 18), child: child),
    );
  }

  // ---------- actions ----------

  void _open(String route, QueueTranscript j) => Navigator.pushNamed(context, route,
      arguments: {'title': j.title, 'jobId': j.id});

  void _toast(String m) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: Text(m, style: const TextStyle(color: _C.text)),
        backgroundColor: _C.card,
        behavior: SnackBarBehavior.floating,
      ));
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
    bool danger = false,
  }) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        backgroundColor: _C.secondaryBg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(title,
            style: const TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 22,
                color: _C.text)),
        content:
            Text(message, style: const TextStyle(color: _C.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel',
                style: TextStyle(color: _C.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action,
                style: TextStyle(color: danger ? _C.error : _C.accent)),
          ),
        ],
      ),
    );
    return r ?? false;
  }

  Future<void> _clearAll() async {
    final items = _terminal;
    if (items.isEmpty) return;
    final ok = await _confirm(
      title: 'Clear notifications?',
      message:
          'Finished and failed alerts are hidden. Your transcripts are kept.',
      action: 'Clear',
    );
    if (!ok) return;
    await _store.dismissAll(items);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: const Text('Notifications cleared',
            style: TextStyle(color: _C.text)),
        backgroundColor: _C.card,
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'Undo',
          textColor: _C.accent,
          onPressed: () {
            for (final j in items) {
              _store.restore(j);
            }
          },
        ),
      ));
  }

  void _dismissOne(QueueTranscript j) {
    _store.dismiss(j);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        content: const Text('Notification dismissed',
            style: TextStyle(color: _C.text)),
        backgroundColor: _C.card,
        behavior: SnackBarBehavior.floating,
        action: SnackBarAction(
          label: 'Undo',
          textColor: _C.accent,
          onPressed: () => _store.restore(j),
        ),
      ));
  }

  Future<void> _removeJob(QueueTranscript j, {required bool running}) async {
    final ok = await _confirm(
      title: j.status == TranscriptStatus.failed ? 'Remove this file?' : 'Cancel this job?',
      message: j.status == TranscriptStatus.failed
          ? '"${j.title}" and its audio will be removed from this device.'
          : '"${j.title}" will be taken out of the queue and its audio removed.',
      action: j.status == TranscriptStatus.failed ? 'Remove' : 'Cancel job',
      danger: true,
    );
    if (!ok) return;
    await _queue.remove(j);
    if (mounted) _toast('Removed');
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    final bool ready = _queue.loaded && _store.loaded;
    return Scaffold(
      backgroundColor: _C.bg,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            Expanded(
              child: !ready
                  ? const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: _C.accent),
                      ),
                    )
                  : AnimatedBuilder(
                      animation: _intro,
                      builder: (context, _) => _body(),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final bool canClear = _terminal.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              tooltip: 'Back',
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.arrow_back, color: _C.text),
            ),
          ),
          const SizedBox(width: 4),
          const Expanded(
            child: Text(
              'Notifications',
              style: TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 26,
                color: _C.text,
              ),
            ),
          ),
          SizedBox(
            width: 44,
            height: 44,
            child: IconButton(
              tooltip: 'Clear finished and failed',
              onPressed: canClear ? _clearAll : null,
              icon: Icon(Icons.done_all,
                  color: canClear ? _C.text : _C.divider),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    final progress = _inProgress;
    final ready = _ready;
    final failed = _failed;

    final showProgress =
        _filter == _Filter.all || _filter == _Filter.progress;
    final showReady = _filter == _Filter.all || _filter == _Filter.ready;
    final showFailed = _filter == _Filter.all || _filter == _Filter.failed;

    final children = <Widget>[];
    int i = 0;

    children.add(_enter(i++, _filters(progress.length, ready.length, failed.length)));
    children.add(const SizedBox(height: 14));

    if (_queue.paused && progress.isNotEmpty && showProgress) {
      children.add(_enter(i++, _pausedBanner()));
      children.add(const SizedBox(height: 14));
    }

    if (showProgress && progress.isNotEmpty) {
      children.add(_sectionLabel('In progress'));
      for (final j in progress) {
        children.add(_enter(i++, _spaced(_activeCard(j, progress))));
      }
    }

    // Finished and failed together, newest first, grouped by day.
    final terminal = _terminal.where((j) {
      if (j.status == TranscriptStatus.done) return showReady;
      return showFailed;
    }).toList();

    String? lastLabel;
    for (final j in terminal) {
      final label = _when(NotificationStore.timeOf(j));
      if (label != lastLabel) {
        children.add(_sectionLabel(label));
        lastLabel = label;
      }
      children.add(_enter(i++, _spaced(_terminalCard(j))));
    }

    final bool empty = children.length <= 2 ||
        (!(showProgress && progress.isNotEmpty) && terminal.isEmpty);
    if (empty) children.add(_empty());

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
      physics: const BouncingScrollPhysics(),
      children: children,
    );
  }

  Widget _spaced(Widget w) =>
      Padding(padding: const EdgeInsets.only(bottom: 10), child: w);

  Widget _sectionLabel(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 6, 0, 10),
        child: Text(t,
            style: const TextStyle(
                fontSize: 12, color: _C.muted, letterSpacing: 0.4)),
      );

  // ---------- filters ----------

  Widget _filters(int p, int r, int f) {
    Widget chip(_Filter value, String label, int count) {
      final bool on = _filter == value;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: _Pressable(
          onTap: () => setState(() => _filter = value),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? _C.accent : _C.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: on ? _C.accent : _C.divider),
            ),
            child: Text(
              count > 0 && value != _Filter.all ? '$label  $count' : label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: on ? _C.bg : _C.text,
              ),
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
          chip(_Filter.all, 'All', p + r + f),
          chip(_Filter.progress, 'In progress', p),
          chip(_Filter.ready, 'Ready', r),
          chip(_Filter.failed, 'Failed', f),
        ],
      ),
    );
  }

  // ---------- paused banner ----------

  Widget _pausedBanner() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: Row(
        children: [
          const Icon(Icons.pause_circle_outline,
              size: 22, color: _C.textSecondary),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Queue is paused',
                    style: TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text)),
                SizedBox(height: 2),
                Text('Waiting files will not start until you resume.',
                    style: TextStyle(fontSize: 12, color: _C.muted)),
              ],
            ),
          ),
          TextButton(
            onPressed: _queue.resumeAll,
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              foregroundColor: _C.accent,
            ),
            child: const Text('Resume'),
          ),
        ],
      ),
    );
  }

  // ---------- cards ----------

  BoxDecoration _cardDecoration({bool fresh = false, Color? tone}) =>
      BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: fresh ? (tone ?? _C.accent).withOpacity(0.55) : _C.divider),
      );

  Widget _iconBubble(Color tone, IconData icon) => Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: tone.withOpacity(0.16),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 19, color: tone),
      );

  Widget _smallButton(String label, VoidCallback onTap,
      {bool filled = false, bool danger = false}) {
    final Color fg = filled ? _C.bg : (danger ? _C.error : _C.accent);
    return _Pressable(
      onTap: onTap,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: filled ? _C.accent : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: filled
              ? null
              : Border.all(
                  color: (danger ? _C.error : _C.accent).withOpacity(0.5)),
        ),
        child: Text(label,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w600, color: fg)),
      ),
    );
  }

  /// Uploading, transcribing or waiting. Updates live.
  Widget _activeCard(QueueTranscript j, List<QueueTranscript> ordered) {
    final bool uploading = j.status == TranscriptStatus.uploading;
    final bool transcribing = j.status == TranscriptStatus.transcribing;
    final bool running = uploading || transcribing;

    final String title = uploading
        ? 'Uploading · ${(j.progress * 100).round()}%'
        : transcribing
            ? 'Transcribing'
            : 'Waiting in queue';

    String detail;
    if (transcribing) {
      detail = 'Turning speech into text. This can take a minute.';
    } else if (uploading) {
      detail = [_size(j.sizeBytes), 'Sending to the transcription service']
          .where((e) => e.isNotEmpty)
          .join(' · ');
    } else {
      final waiting = ordered.where((e) => !_isRunning(e)).toList();
      final int pos = waiting.indexOf(j) + 1;
      detail = _queue.paused
          ? 'Paused'
          : [if (pos > 0) 'Number $pos in line', _size(j.sizeBytes)]
              .where((e) => e.isNotEmpty)
              .join(' · ');
    }

    return _Pressable(
      onTap: () {
        if (running) _open(_Routes.processing, j);
      },
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: _cardDecoration(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 40,
                  height: 40,
                  child: running
                      ? const Padding(
                          padding: EdgeInsets.all(8),
                          child: CircularProgressIndicator(
                              strokeWidth: 2.5, color: _C.accent),
                        )
                      : _iconBubble(_C.textSecondary, Icons.schedule),
                ),
                const SizedBox(width: 12),
                Expanded(child: _texts(title, j.title, detail)),
                const SizedBox(width: 8),
                Text(_ago(j.createdAt),
                    style: const TextStyle(fontSize: 12, color: _C.muted)),
              ],
            ),
            if (running) ...[
              const SizedBox(height: 12),
              _RunningBar(value: uploading ? j.progress : null),
            ],
            const SizedBox(height: 12),
            Row(
              children: [
                if (running)
                  _smallButton(
                      'View progress', () => _open(_Routes.processing, j)),
                if (!running)
                  _smallButton(
                    'Cancel',
                    () => _removeJob(j, running: false),
                    danger: true,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Finished or failed. Swipe left to dismiss.
  Widget _terminalCard(QueueTranscript j) {
    final bool failed = j.status == TranscriptStatus.failed;
    final DateTime at = NotificationStore.timeOf(j);
    final bool fresh = _seenBefore != null && at.isAfter(_seenBefore!);
    final Color tone = failed ? _C.error : _C.accent;

    final String title = failed ? 'Transcription failed' : 'Transcript ready';
    final String detail = failed
        ? ((j.error == null || j.error!.isEmpty)
            ? 'Something went wrong.'
            : j.error!)
        : [_dur(j.durationSec), _lang(j.language), _size(j.sizeBytes)]
            .where((e) => e.isNotEmpty)
            .join(' · ');

    return Dismissible(
      key: ValueKey(NotificationStore.keyOf(j)),
      direction: DismissDirection.endToStart,
      onDismissed: (_) => _dismissOne(j),
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 22),
        decoration: BoxDecoration(
          color: _C.secondaryBg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: const Icon(Icons.close, color: _C.textSecondary),
      ),
      child: _Pressable(
        onTap: () {
          if (!failed) _open(_Routes.transcript, j);
        },
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: _cardDecoration(fresh: fresh, tone: tone),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _iconBubble(
                      tone, failed ? Icons.error_outline : Icons.check),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _texts(title, j.title, detail,
                        detailColor: failed ? _C.error : _C.muted,
                        bold: fresh),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(_ago(at),
                          style:
                              const TextStyle(fontSize: 12, color: _C.muted)),
                      if (fresh) ...[
                        const SizedBox(height: 6),
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                              color: _C.accent, shape: BoxShape.circle),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  if (failed) ...[
                    _smallButton('Retry', () {
                      _queue.retry(j);
                      _toast('Back in the queue');
                    }, filled: true),
                    const SizedBox(width: 8),
                    _smallButton('Remove',
                        () => _removeJob(j, running: false),
                        danger: true),
                  ] else
                    _smallButton('Open transcript',
                        () => _open(_Routes.transcript, j)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _texts(String title, String name, String detail,
      {Color detailColor = _C.muted, bool bold = true}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title,
            style: TextStyle(
                fontWeight: bold ? FontWeight.w600 : FontWeight.w500,
                color: _C.text)),
        const SizedBox(height: 2),
        Text(name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: _C.textSecondary)),
        if (detail.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(detail,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: detailColor)),
        ],
      ],
    );
  }

  // ---------- empty ----------

  Widget _empty() {
    final String msg;
    switch (_filter) {
      case _Filter.progress:
        msg = 'Nothing is uploading or waiting right now.';
        break;
      case _Filter.ready:
        msg = 'No finished transcripts to show.';
        break;
      case _Filter.failed:
        msg = 'No failed transcriptions.';
        break;
      case _Filter.all:
        msg =
            'Updates about your queue show up here: uploads, finished transcripts and failures.';
        break;
    }
    return Padding(
      padding: const EdgeInsets.only(top: 60),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(
                color: _C.card, shape: BoxShape.circle),
            child: const Icon(Icons.notifications_none,
                size: 28, color: _C.muted),
          ),
          const SizedBox(height: 14),
          const Text('All quiet',
              style: TextStyle(
                  fontFamily: 'Newsreader',
                  fontFamilyFallback: ['Georgia', 'serif'],
                  fontSize: 22,
                  color: _C.text)),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(msg,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, color: _C.muted)),
          ),
        ],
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
        scale: _down ? 0.97 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Real progress while uploading; a sliding segment while the server works
/// (it reports no percentage). Runs its own animation, so only this bar
/// repaints.
class _RunningBar extends StatefulWidget {
  /// 0..1, or null for the sliding segment.
  final double? value;
  const _RunningBar({this.value});

  @override
  State<_RunningBar> createState() => _RunningBarState();
}

class _RunningBarState extends State<_RunningBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void initState() {
    super.initState();
    if (widget.value == null) _c.repeat();
  }

  @override
  void didUpdateWidget(covariant _RunningBar old) {
    super.didUpdateWidget(old);
    if (widget.value == null && !_c.isAnimating) {
      _c.repeat();
    } else if (widget.value != null && _c.isAnimating) {
      _c.stop();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 4,
        child: LayoutBuilder(builder: (context, box) {
          final double w = box.maxWidth;
          final double seg = w * 0.35;
          return AnimatedBuilder(
            animation: _c,
            builder: (context, _) => Stack(
              children: [
                Container(color: _C.divider),
                if (widget.value == null)
                  Positioned(
                    left: -seg + (w + seg) * _c.value,
                    width: seg,
                    top: 0,
                    bottom: 0,
                    child: Container(color: _C.accent),
                  )
                else
                  FractionallySizedBox(
                    widthFactor: widget.value!.clamp(0.0, 1.0),
                    child: Container(color: _C.accent),
                  ),
              ],
            ),
          );
        }),
      ),
    );
  }
}