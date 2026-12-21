import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:verbal/Screens/Pages/Cards/daily_limit_card.dart';
import 'package:verbal/Services/notification_store.dart';
import 'package:verbal/Services/transcription_queue.dart';

/// Verbal home dashboard, connected to the real data.
///
/// - In Queue: every transcription that is uploading, transcribing, waiting or
///   failed, each with its real status and progress. Hidden when the queue is
///   empty. Running rows open the Processing page, the header opens the Queue.
/// - Recent Transcriptions: your latest finished transcripts (real title, date,
///   duration, language). Tap opens the transcript.
/// - Your Activity: minutes transcribed this month, transcript count and saved
///   moments, all computed from your own data.
/// - Daily limit: how many of the 10 daily uploads (and minutes) are left today.
/// - Bell (top right): opens the Notifications page; the dot shows unread
///   finished / failed transcriptions.
/// - Bottom bar: Home, Queue, Record, Import, Profile (Library is reached
///   from "See all" under Recent Transcriptions).
///
/// Routes used: /record /import /queue /processing /library /profile
/// /transcript /usage /notifications
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _Routes {
  static const String record = '/record';
  static const String import = '/import';
  static const String queue = '/queue';
  static const String processing = '/processing';
  static const String library = '/library';
  static const String profile = '/profile';
  static const String transcript = '/transcript';
  static const String usage = '/usage';
  static const String notifications = '/notifications';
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

class _HomePageState extends State<HomePage> with TickerProviderStateMixin {
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  final TranscriptQueue _queue = TranscriptQueue.instance;
  final NotificationStore _notes = NotificationStore.instance;

  late final AnimationController _intro;
  late final AnimationController _loop;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..forward();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat();
    _queue.addListener(_refresh);
    _notes.addListener(_refresh);
    _queue.ensureLoaded();
    _notes.ensureLoaded();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _queue.removeListener(_refresh);
    _notes.removeListener(_refresh);
    _intro.dispose();
    _loop.dispose();
    super.dispose();
  }

  void _open(String route, {Object? args}) =>
      Navigator.pushNamed(context, route, arguments: args);

  String get _greeting {
    final int h = DateTime.now().hour;
    if (h < 12) return 'Good morning';
    if (h < 18) return 'Good afternoon';
    return 'Good evening';
  }

  // ---------- data helpers ----------

  String _when(DateTime d) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${_months[d.month - 1]} ${d.day}';
  }

  String _dur(double? sec) {
    if (sec == null || sec <= 0) return '';
    final int m = (sec / 60).round();
    if (sec < 60) return '${sec.round()} sec';
    if (m < 60) return '$m min';
    final int h = m ~/ 60;
    final int r = m % 60;
    return r == 0 ? '$h h' : '$h h $r min';
  }

  String _lang(String? l) {
    if (l == null || l.isEmpty) return '';
    return l[0].toUpperCase() + l.substring(1);
  }

  bool _isVideo(String path) {
    final p = path.toLowerCase();
    return p.endsWith('.mp4') ||
        p.endsWith('.mov') ||
        p.endsWith('.mkv') ||
        p.endsWith('.webm');
  }

  double get _minutesThisMonth {
    final now = DateTime.now();
    double sec = 0;
    for (final j in _queue.completed) {
      final d = j.finishedAt ?? j.createdAt;
      if (d.year == now.year && d.month == now.month) {
        sec += j.durationSec ?? 0;
      }
    }
    return sec / 60;
  }

  int get _transcriptsThisMonth {
    final now = DateTime.now();
    return _queue.completed.where((j) {
      final d = j.finishedAt ?? j.createdAt;
      return d.year == now.year && d.month == now.month;
    }).length;
  }

  /// Progress 0..1 of [start]..[end] on the intro timeline.
  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final double p = _p(start, start + 0.30);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 24), child: child),
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    final recent = _queue.completed.take(3).toList();
    final bool hasQueue = _queue.active.isNotEmpty || _queue.failed.isNotEmpty;

    return Scaffold(
      backgroundColor: _C.bg,
      body: AnimatedBuilder(
        animation: Listenable.merge([_intro, _loop]),
        builder: (context, _) {
          return Column(
            children: [
              Expanded(
                child: SafeArea(
                  bottom: false,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                    physics: const BouncingScrollPhysics(),
                    children: [
                      _enter(0.00, _header()),
                      const SizedBox(height: 22),
                      _enter(
                        0.10,
                        Text(
                          _greeting,
                          style: const TextStyle(
                              fontSize: 12, color: _C.muted),
                        ),
                      ),
                      const SizedBox(height: 6),
                      _enter(0.14, _featuredCard()),
                      _enter(0.18, const DailyLimitCard()),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child: hasQueue
                            ? Padding(
                                padding: const EdgeInsets.only(top: 20),
                                child: _enter(0.22, _queueSection()),
                              )
                            : const SizedBox(width: double.infinity),
                      ),
                      const SizedBox(height: 26),
                      _enter(
                        0.30,
                        _sectionHeader(
                            'Recent Transcriptions', 'See all', _Routes.queue),
                      ),
                      const SizedBox(height: 4),
                      _enter(0.34, _recentSection(recent)),
                      const SizedBox(height: 26),
                      _enter(
                        0.46,
                        _sectionHeader('Your Activity'),
                      ),
                      const SizedBox(height: 12),
                      _enter(0.50, _usageCard()),
                    ],
                  ),
                ),
              ),
              _enter(0.50, _bottomNav()),
            ],
          );
        },
      ),
    );
  }

  // ---------- header ----------

  Widget _header() {
    final int unread = _notes.unread(_queue);
    final double pulse = 0.5 + 0.5 * math.sin(_loop.value * 2 * math.pi);
    return Row(
      children: [
        const Expanded(
          child: Text(
            'Verbal',
            style: TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 30,
              color: _C.text,
            ),
          ),
        ),
        Semantics(
          label: 'Notifications',
          button: true,
          child: _Pressable(
            onTap: () => _open(_Routes.notifications),
            child: Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _C.card,
                shape: BoxShape.circle,
                border: Border.all(color: _C.divider),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.notifications_none,
                      size: 20, color: _C.text),
                  if (unread > 0)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 8 + pulse * 2,
                        height: 8 + pulse * 2,
                        decoration: BoxDecoration(
                          color: _C.accent,
                          shape: BoxShape.circle,
                          border: Border.all(color: _C.card, width: 1.5),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  // ---------- featured card ----------

  Widget _featuredCard() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(24),
      child: SizedBox(
        height: 300,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const CustomPaint(painter: _LandscapePainter()),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0.25, 0.78],
                  colors: [Color(0x00171916), Color(0xE6171916)],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Turn your conversations into insights.',
                    style: TextStyle(
                      fontFamily: 'Newsreader',
                      fontFamilyFallback: ['Georgia', 'serif'],
                      fontSize: 30,
                      height: 1.1,
                      letterSpacing: -0.3,
                      color: _C.text,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Record live or import a file. Timestamps included.',
                    style: TextStyle(fontSize: 13, color: Color(0xFFD8D6C8)),
                  ),
                  const SizedBox(height: 14),
                  _Pressable(
                    onTap: () => _open(_Routes.record),
                    child: Container(
                      height: 52,
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      decoration: BoxDecoration(
                        color: _C.text,
                        borderRadius: BorderRadius.circular(26),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Start Recording',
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
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- in queue ----------

  /// Running jobs first, then waiting (oldest first), then failed.
  List<QueueTranscript> get _queueJobs {
    int rank(QueueTranscript j) {
      switch (j.status) {
        case TranscriptStatus.uploading:
        case TranscriptStatus.transcribing:
          return 0;
        case TranscriptStatus.waiting:
          return 1;
        default:
          return 2;
      }
    }

    final list = [..._queue.active, ..._queue.failed];
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.createdAt.compareTo(b.createdAt);
    });
    return list;
  }

  Widget _queueSection() {
    final jobs = _queueJobs;
    const int maxRows = 3;
    final shown = jobs.take(maxRows).toList();
    final int hidden = jobs.length - shown.length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionHeader(
            'In Queue', hidden > 0 ? 'See all ${jobs.length}' : 'Open', _Routes.queue),
        const SizedBox(height: 4),
        for (final j in shown)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _queueRow(j),
          ),
      ],
    );
  }

  Widget _queueRow(QueueTranscript job) {
    final bool uploading = job.status == TranscriptStatus.uploading;
    final bool transcribing = job.status == TranscriptStatus.transcribing;
    final bool failed = job.status == TranscriptStatus.failed;
    final bool running = uploading || transcribing;

    final String status = failed
        ? (job.error == null || job.error!.isEmpty
            ? 'Failed · tap to retry'
            : 'Failed · ${job.error}')
        : uploading
            ? 'Uploading · ${(job.progress * 100).round()}%'
            : transcribing
                ? 'Transcribing speech'
                : 'Waiting in queue';

    return _Pressable(
      onTap: () => running
          ? _open(_Routes.processing,
              args: {'title': job.title, 'jobId': job.id})
          : _open(_Routes.queue),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: _cardDecoration(),
        child: Row(
          children: [
            SizedBox(
              width: 36,
              height: 36,
              child: running
                  ? Transform.rotate(
                      angle: _loop.value * 2 * math.pi * 1.6,
                      child: CustomPaint(painter: _SpinnerPainter()),
                    )
                  : Container(
                      decoration: BoxDecoration(
                        color: (failed ? _C.error : _C.textSecondary)
                            .withOpacity(0.16),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                          failed ? Icons.error_outline : Icons.schedule,
                          size: 18,
                          color: failed ? _C.error : _C.textSecondary),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 12, color: failed ? _C.error : _C.muted),
                  ),
                  if (running) ...[
                    const SizedBox(height: 8),
                    _ProgressBar(
                      value: uploading ? job.progress : 0,
                      height: 4,
                      sweep: transcribing ? _loop.value : null,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right, color: _C.textSecondary),
          ],
        ),
      ),
    );
  }

  // ---------- recent ----------

  /// [action] and [route] are optional: without them the header is only a
  /// title (no button on the right).
  Widget _sectionHeader(String title, [String? action, String? route]) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontFamily: 'Newsreader',
            fontFamilyFallback: ['Georgia', 'serif'],
            fontSize: 21,
            color: _C.text,
          ),
        ),
        if (action != null && route != null)
          TextButton(
            onPressed: () => _open(route),
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 44),
              foregroundColor: _C.accent,
            ),
            child: Text(action, style: const TextStyle(fontSize: 13)),
          )
        else
          const SizedBox(height: 44), // same header height as the others
      ],
    );
  }

  Widget _recentSection(List<QueueTranscript> recent) {
    if (!_queue.loaded) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 28),
        child: Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: _C.accent),
          ),
        ),
      );
    }
    if (recent.isEmpty) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.all(20),
        decoration: _cardDecoration(),
        child: const Column(
          children: [
            Icon(Icons.graphic_eq, size: 28, color: _C.muted),
            SizedBox(height: 8),
            Text('No transcriptions yet',
                style: TextStyle(
                    fontWeight: FontWeight.w500, color: _C.text)),
            SizedBox(height: 2),
            Text('Record a conversation or import a file to begin.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: _C.muted)),
          ],
        ),
      );
    }
    return Column(
      children: [
        for (int i = 0; i < recent.length; i++)
          _recentRow(recent[i], last: i == recent.length - 1),
      ],
    );
  }

  Widget _recentRow(QueueTranscript j, {bool last = false}) {
    final meta = [
      _when(j.finishedAt ?? j.createdAt),
      _dur(j.durationSec),
      _lang(j.language),
    ].where((e) => e.isNotEmpty).join(' · ');

    return _Pressable(
      onTap: () =>
          _open(_Routes.transcript, args: {'title': j.title, 'jobId': j.id}),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          border: last
              ? null
              : const Border(bottom: BorderSide(color: _C.divider)),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: _C.secondaryBg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(
                  _isVideo(j.path) ? Icons.videocam_outlined : Icons.mic_none,
                  size: 20,
                  color: _C.accent),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    j.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.w500, color: _C.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _C.muted),
                  ),
                ],
              ),
            ),
            Container(
              height: 24,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _C.accent.withOpacity(0.16),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Ready',
                style: TextStyle(fontSize: 12, color: _C.accent),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ---------- activity ----------

  Widget _usageCard() {
    final double t = _p(0.48, 0.95);
    final int minutes = (_minutesThisMonth * t).round();
    final int count = _transcriptsThisMonth;

    Widget stat(IconData icon, String value, String label) => Expanded(
          child: Row(
            children: [
              Icon(icon, size: 16, color: _C.textSecondary),
              const SizedBox(width: 8),
              Flexible(
                child: Text('$value $label',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _C.muted)),
              ),
            ],
          ),
        );

    return _Pressable(
      onTap: () => _open(_Routes.usage),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: _cardDecoration(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Minutes transcribed this month',
              style: TextStyle(fontSize: 12, color: _C.muted),
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  '$minutes',
                  style: const TextStyle(
                    fontFamily: 'Newsreader',
                    fontFamilyFallback: ['Georgia', 'serif'],
                    fontSize: 38,
                    height: 1.1,
                    color: _C.text,
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'min',
                  style: TextStyle(fontSize: 16, color: _C.textSecondary),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                stat(Icons.description_outlined, '$count',
                    count == 1 ? 'transcript' : 'transcripts'),
                stat(Icons.hourglass_empty, '${_queue.active.length}',
                    'in queue'),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ---------- bottom nav ----------

  Widget _bottomNav() {
    final double halo = _loop.value;
    return Container(
      height: 84,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
      decoration: const BoxDecoration(
        color: _C.secondaryBg,
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: Row(
        children: [
          _NavItem(
            icon: Icons.home_outlined,
            label: 'Home',
            selected: true,
            onTap: () {},
          ),
          _NavItem(
            icon: Icons.view_list_outlined,
            label: 'Queue',
            onTap: () => _open(_Routes.queue),
          ),
          Expanded(
            child: Center(
              child: Transform.translate(
                offset: const Offset(0, -20),
                child: SizedBox(
                  width: 78,
                  height: 78,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      // Expanding halo behind Record.
                      Opacity(
                        opacity: (1 - halo) * 0.35,
                        child: Container(
                          width: 58 + halo * 20,
                          height: 58 + halo * 20,
                          decoration: const BoxDecoration(
                            color: _C.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                      _Pressable(
                        onTap: () => _open(_Routes.record),
                        child: Container(
                          width: 58,
                          height: 58,
                          decoration: const BoxDecoration(
                            color: _C.accent,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Color(0x59000000),
                                blurRadius: 20,
                                offset: Offset(0, 8),
                              ),
                            ],
                          ),
                          child: const Icon(Icons.mic,
                              size: 26, color: _C.bg),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          _NavItem(
            icon: Icons.file_upload_outlined,
            label: 'Import',
            onTap: () => _open(_Routes.import),
          ),
          _NavItem(
            icon: Icons.person_outline,
            label: 'Profile',
            onTap: () => _open(_Routes.profile),
          ),
        ],
      ),
    );
  }

  BoxDecoration _cardDecoration() => BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      );
}

// ---------- reusable widgets ----------

/// Scales down slightly while pressed.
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

class _NavItem extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _NavItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final Color color = selected ? _C.accent : _C.muted;
    return Expanded(
      child: _Pressable(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              decoration: BoxDecoration(
                color: selected
                    ? _C.accent.withOpacity(0.14)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Icon(icon, size: 22, color: color),
            ),
            const SizedBox(height: 2),
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 250),
              style: TextStyle(fontSize: 11, color: color),
              child: Text(label),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressBar extends StatelessWidget {
  final double value;
  final double height;

  /// When set (0..1 loop), shows a sliding segment instead of [value].
  final double? sweep;
  const _ProgressBar({required this.value, required this.height, this.sweep});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: LayoutBuilder(builder: (context, c) {
          final double w = c.maxWidth;
          final double seg = w * 0.35;
          return Stack(
            children: [
              Container(color: _C.divider),
              if (sweep != null)
                Positioned(
                  left: -seg + (w + seg) * sweep!,
                  width: seg,
                  top: 0,
                  bottom: 0,
                  child: Container(color: _C.accent),
                )
              else
                FractionallySizedBox(
                  widthFactor: value.clamp(0.0, 1.0),
                  child: Container(color: _C.accent),
                ),
            ],
          );
        }),
      ),
    );
  }
}

// ---------- painters ----------

class _SpinnerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Rect r = Offset.zero & size;
    final Rect inner = r.deflate(2);
    canvas.drawArc(
      inner,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = _C.divider,
    );
    canvas.drawArc(
      inner,
      -math.pi / 2,
      math.pi / 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..color = _C.accent,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// Static misty landscape for the featured card.
class _LandscapePainter extends CustomPainter {
  const _LandscapePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Rect rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFCFC8A6), Color(0xFF6F7660)],
        ).createShader(rect),
    );

    void hills(Color color, double dx, List<List<double>> pts) {
      final Path p = Path()..moveTo(-20 + dx, pts.first[1] * h);
      for (final pt in pts) {
        p.lineTo(pt[0] * (w + 40) - 20 + dx, pt[1] * h);
      }
      p
        ..lineTo(w + 20 + dx, h)
        ..lineTo(-20 + dx, h)
        ..close();
      canvas.drawPath(p, Paint()..color = color);
    }

    hills(const Color(0xCC5B6250), 0, [
      [0.00, 0.50],
      [0.16, 0.35],
      [0.30, 0.47],
      [0.49, 0.27],
      [0.70, 0.47],
      [0.86, 0.35],
      [1.00, 0.45],
    ]);
    hills(const Color(0xFF3D4436), 0, [
      [0.00, 0.62],
      [0.20, 0.47],
      [0.39, 0.57],
      [0.59, 0.42],
      [0.81, 0.58],
      [1.00, 0.50],
    ]);
    hills(const Color(0xFF252A21), 0, [
      [0.00, 0.73],
      [0.26, 0.65],
      [0.51, 0.71],
      [0.77, 0.64],
      [1.00, 0.68],
    ]);
  }

  @override
  bool shouldRepaint(covariant _LandscapePainter old) => false;
}