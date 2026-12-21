import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Services/transcription_service.dart';

/// Verbal "05 Transcript details" screen, built from the prototype frame and
/// connected to the real transcription result.
///
/// Setup: add `just_audio: ^0.9.36` (check pub.dev for the latest) to
/// pubspec.yaml. It plays the actual recording that was transcribed.
///
/// Real data (route arguments {'jobId': String, 'title': String}, sent by the
/// Queue and Transcription pages):
/// - the transcript, language, duration and word timings are loaded from the
///   saved result with `TranscriptQueue.instance.loadTranscript(jobId)`,
/// - the audio player plays the real file; tap a word, a timestamp or the
///   waveform to jump to that moment, the current word follows playback and
///   the list scrolls with it.
///
/// With a plain String (or no arguments) the page shows the prototype's
/// sample transcript with a simulated clock, so the design can be previewed.
///
/// Whisper on Groq does not label speakers and gives no per-word confidence,
/// so real transcripts show an unlabeled "Speaker" and hide the confidence
/// chip.
class TranscriptPage extends StatefulWidget {
  const TranscriptPage({super.key});

  static const String bookmarksRoute = '/bookmarks';
  static const String exportRoute = '/export';
  static const String editorRoute = '/editor';

  @override
  State<TranscriptPage> createState() => _TranscriptPageState();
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
  static const Color s1 = Color(0xFFA7B77A);
  static const Color s2 = Color(0xFFD6BE8C);
  static const Color s3 = Color(0xFF8DAAA6);
}

class _W {
  final String t;
  final double start;
  final double end;
  final bool low;
  final int seg;
  final int flat;
  const _W(this.t, this.start, this.end, this.low, this.seg, this.flat);
}

class _S {
  final String name;
  final String ini;
  final Color color;
  final double start;
  final List<_W> words;
  final GlobalKey key = GlobalKey();
  _S(this.name, this.ini, this.color, this.start, this.words);
}

class _TranscriptPageState extends State<TranscriptPage>
    with TickerProviderStateMixin {
  static const List<String> _speedLabels = ['1.0×', '1.25×', '1.5×', '2.0×'];
  static const List<double> _speeds = [1.0, 1.25, 1.5, 2.0];
  static const int _barCount = 60;
  static const List<String> _months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
  ];

  final TranscriptQueue _queue = TranscriptQueue.instance;

  late final AnimationController _intro;
  late final AnimationController _playC;
  late final List<double> _bars;

  final ScrollController _scroll = ScrollController();
  final TextEditingController _query = TextEditingController();

  // loading / mode
  bool _loading = true;
  bool _loaded = false;
  String? _error;
  bool _demo = false;
  String _title = '';
  String _meta = '';
  String _jobId = '';

  // transcript
  final List<_S> _segs = [];
  final List<_W> _flat = [];
  bool _hasConf = false;
  int _wordCount = 0;

  // playback
  AudioPlayer? _audio;
  String? _audioNote;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _demoTimer;
  double _pos = 0;
  double _duration = 0;
  bool _playing = false;
  int _speedIdx = 0;
  bool _skipSilence = false;
  bool _loopOn = false;

  // ui
  bool _conf = true;
  bool _highlightTool = true;
  bool _searchOpen = false;
  bool _playerHidden = false;
  int _lastSeg = -1;
  final Set<int> _highlighted = {};

  @override
  void initState() {
    super.initState();
    _bars = List.generate(_barCount, (i) {
      final double a =
          (math.sin(i * 0.45) * 0.6 + math.sin(i * 1.4) * 0.4).abs();
      return 6 + a * 30;
    });

    _intro = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1500));
    _playC = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 250));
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
    _demoTimer?.cancel();
    for (final s in _subs) {
      s.cancel();
    }
    _audio?.dispose();
    _intro.dispose();
    _playC.dispose();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  // ---------- loading ----------

  Future<void> _load(Object? args) async {
    String? jobId;
    String title = '';
    double? seek;
    if (args is Map) {
      final String j = args['jobId']?.toString() ?? '';
      jobId = j.isEmpty ? null : j;
      title = '${args['title'] ?? ''}';
      final sk = args['seek'];
      if (sk is num) seek = sk.toDouble(); // opened from a saved moment
    } else if (args is String) {
      title = args;
    }

    if (jobId == null) {
      _buildDemo(title);
    } else {
      await _queue.ensureLoaded();
      final QueueTranscript? job = _queue.byId(jobId);
      final Transcript? t = job == null ? null : await _queue.loadTranscript(jobId);
      if (!mounted) return;
      if (job == null || t == null) {
        setState(() {
          _loading = false;
          _title = title;
          _error = 'This transcript could not be found on this device.';
        });
        _intro.forward();
        return;
      }
      _jobId = jobId;
      _buildReal(job, t);
      await _initAudio(job.path);
    }

    if (!mounted) return;
    setState(() => _loading = false);
    _intro.forward();
    if (seek != null) _seek(seek);
  }

  /// Reloads the saved transcript after the Editor saved changes.
  Future<void> _reload() async {
    if (_demo || _jobId.isEmpty) return;
    final job = _queue.byId(_jobId);
    final t = await _queue.loadTranscript(_jobId);
    if (!mounted || job == null || t == null) return;
    final double keep = _pos;
    setState(() {
      _segs.clear();
      _flat.clear();
      _highlighted.clear();
      _lastSeg = -1;
      _buildReal(job, t);
      _pos = keep;
    });
  }

  void _buildReal(QueueTranscript job, Transcript t) {
    _demo = false;
    _title = job.title;

    final List<String> names = [];
    final cols = [_C.s1, _C.s2, _C.s3];
    int flat = 0;

    for (int i = 0; i < t.segments.length; i++) {
      final TSegment s = t.segments[i];
      final String name = (s.speaker == null || s.speaker!.isEmpty) ? 'Speaker' : s.speaker!;
      if (!names.contains(name)) names.add(name);
      final Color color = name == 'Speaker' ? _C.s3 : cols[names.indexOf(name) % 3];

      final words = <_W>[];
      if (s.words.isNotEmpty) {
        for (final w in s.words) {
          words.add(_W(w.text, w.start, w.end, false, i, flat++));
        }
      } else {
        // No word timings: spread the words evenly over the segment.
        final parts = s.text.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
        final double span = (s.end - s.start) / math.max(1, parts.length);
        for (int k = 0; k < parts.length; k++) {
          words.add(_W(parts[k], s.start + k * span, s.start + (k + 1) * span,
              false, i, flat++));
        }
      }
      _segs.add(_S(name, name == 'Speaker' ? '?' : name[0].toUpperCase(),
          color, s.start, words));
    }

    _finishBuild();
    _hasConf = false;
    _duration = t.duration > 0 ? t.duration : (_flat.isEmpty ? 0 : _flat.last.end);
    final DateTime d = job.finishedAt ?? job.createdAt;
    final String lang = t.language.isEmpty
        ? ''
        : t.language[0].toUpperCase() + t.language.substring(1);
    _meta = [
      '${_months[d.month - 1]} ${d.day}',
      if (_duration > 0) _fmt(_duration),
      if (lang.isNotEmpty) lang,
      '$_wordCount words',
    ].join(' · ');
    _pos = 0;
  }

  void _buildDemo(String title) {
    _demo = true;
    _title = title.isEmpty ? 'Q4 Budget Planning' : title;

    // The three segments from the prototype. ~word~ marks low confidence.
    final raw = [
      ('John', 'J', _C.s1, 422.0, 443.0,
          "Let's start with the Q4 numbers. Marketing spend came in about ~eight~ percent under plan, mostly because the regional campaign slipped into January."),
      ('Maria', 'M', _C.s2, 444.0, 470.0,
          "That slip helps cash flow, but we still owe the agency the first installment. I'd rather keep the contingency at ten percent until the vendor quotes are final."),
      ('Speaker 3', '?', _C.s3, 471.0, 482.0,
          "Can we also review headcount? Two of the open roles won't start before ~March~."),
    ];

    int flat = 0;
    for (int i = 0; i < raw.length; i++) {
      final r = raw[i];
      final parts = r.$6.split(' ');
      final double span = (r.$5 - r.$4) / parts.length;
      final words = <_W>[];
      for (int k = 0; k < parts.length; k++) {
        final bool low = parts[k].startsWith('~');
        words.add(_W(parts[k].replaceAll('~', ''), r.$4 + k * span,
            r.$4 + (k + 1) * span, low, i, flat++));
      }
      _segs.add(_S(r.$1, r.$2, r.$3, r.$4, words));
    }

    _finishBuild();
    _hasConf = true;
    _duration = 2528; // 42:08
    _meta = 'Nov 4 · 42:08 · English · 3 speakers';
    _pos = 444; // 07:24

    _demoTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted || !_demo || !_playing) return;
      setState(() {
        _pos += 0.1 * _speeds[_speedIdx];
        final double end = _flat.last.end;
        if (_pos >= end) {
          if (_loopOn) {
            _pos = _segs.first.start;
          } else {
            _pos = end;
            _setPlaying(false);
          }
        }
      });
      _followScroll();
    });
  }

  void _finishBuild() {
    _flat.clear();
    for (final s in _segs) {
      _flat.addAll(s.words);
    }
    _wordCount = _flat.length;
  }

  Future<void> _initAudio(String path) async {
    final player = AudioPlayer();
    try {
      final Duration? d = await player.setFilePath(path);
      if (d != null && _duration <= 0) _duration = d.inMilliseconds / 1000;
      _audio = player;

      _subs.add(player.positionStream.listen((Duration p) {
        if (!mounted) return;
        setState(() => _pos = p.inMilliseconds / 1000);
        _followScroll();
      }));
      _subs.add(player.playerStateStream.listen((PlayerState s) {
        if (!mounted) return;
        _setPlaying(s.playing && s.processingState != ProcessingState.completed);
        if (s.processingState == ProcessingState.completed && !_loopOn) {
          player.pause();
          player.seek(Duration.zero);
        }
      }));
    } catch (_) {
      await player.dispose();
      _audioNote = 'The audio file could not be loaded, so playback is off.';
    }
  }

  // ---------- playback ----------

  void _setPlaying(bool p) {
    if (_playing == p) return;
    setState(() => _playing = p);
    p ? _playC.forward() : _playC.reverse();
  }

  int get _cur {
    if (_flat.isEmpty) return -1;
    int lo = 0, hi = _flat.length - 1, ans = -1;
    while (lo <= hi) {
      final int mid = (lo + hi) >> 1;
      if (_flat[mid].start <= _pos) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (ans >= 0 && _pos > _flat[ans].end + 0.8) return -1;
    return ans;
  }

  bool get _canPlay => _demo || _audio != null;

  Future<void> _togglePlay() async {
    if (!_canPlay) return;
    if (_demo) {
      if (!_playing && _pos >= _flat.last.end) _pos = _segs.first.start;
      _setPlaying(!_playing);
      return;
    }
    final a = _audio!;
    if (a.playing) {
      await a.pause();
    } else {
      a.play();
    }
  }

  void _seek(double sec) {
    final double max = _duration > 0 ? _duration : double.infinity;
    final double s = sec.clamp(0.0, max);
    setState(() => _pos = s);
    _audio?.seek(Duration(milliseconds: (s * 1000).round()));
    _followScroll();
  }

  void _skip(double secs) => _seek(_pos + secs);

  void _cycleSpeed() {
    setState(() => _speedIdx = (_speedIdx + 1) % _speeds.length);
    _audio?.setSpeed(_speeds[_speedIdx]);
  }

  Future<void> _toggleSilence() async {
    setState(() => _skipSilence = !_skipSilence);
    try {
      await _audio?.setSkipSilenceEnabled(_skipSilence);
    } catch (_) {}
  }

  void _toggleLoop() {
    setState(() => _loopOn = !_loopOn);
    _audio?.setLoopMode(_loopOn ? LoopMode.one : LoopMode.off);
  }

  void _followScroll() {
    if (!_playing) return;
    final int c = _cur;
    if (c < 0) return;
    final int s = _flat[c].seg;
    if (s == _lastSeg) return;
    _lastSeg = s;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _segs[s].key.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.15,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        );
      } else if (_scroll.hasClients) {
        _scroll.animateTo(
          (s * 120.0).clamp(0.0, _scroll.position.maxScrollExtent),
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  // ---------- navigation ----------

  /// Arguments for the Bookmarks page: where we are, and what is being said.
  Map<String, dynamic> get _bookmarkArgs {
    String? quote;
    final int c = _cur;
    if (c >= 0) quote = _segs[_flat[c].seg].words.map((w) => w.t).join(' ');
    return {
      'jobId': _jobId,
      'title': _title,
      'position': _pos,
      if (quote != null) 'quote': quote,
    };
  }

  Object get _args => _demo ? _title : {'title': _title, 'jobId': _jobId};

  // ---------- helpers ----------

  String _fmt(double s) {
    final int t = s.floor();
    final int h = t ~/ 3600;
    final int m = (t % 3600) ~/ 60;
    final int ss = t % 60;
    final String mm = m.toString().padLeft(2, '0');
    final String sec = ss.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$sec' : '$mm:$sec';
  }

  String _clean(String w) =>
      w.toLowerCase().replaceAll(RegExp(r"[^a-z0-9']"), '');

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child, {bool fromBottom = false}) {
    final double p = _p(start, start + 0.3);
    return Opacity(
      opacity: p,
      child: Transform.translate(
        offset: Offset(0, (1 - p) * (fromBottom ? 40 : 20)),
        child: child,
      ),
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      // The keyboard (opened by the search field) overlays the page instead of
      // squeezing the fixed-height header/player/toolbar, which caused the
      // bottom overflow.
      resizeToAvoidBottomInset: false,
      body: SafeArea(
        bottom: false,
        child: AnimatedBuilder(
          animation: Listenable.merge([_intro, _playC]),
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
            if (_error != null) return _errorView();
            return _content();
          },
        ),
      ),
    );
  }

  Widget _errorView() {
    return Column(
      children: [
        _enter(0, _header()),
        Expanded(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(_error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _C.textSecondary, height: 1.4)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _content() {
    return Column(
      children: [
        _enter(0.0, _header()),
        _enter(0.06, _titleBlock()),
        _enter(
          0.12,
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _playerHidden
                ? const SizedBox(width: double.infinity)
                : _playerCard(),
          ),
        ),
        Expanded(child: _transcript()),
        _enter(0.5, _toolbar(), fromBottom: true),
      ],
    );
  }

  // ---------- header ----------

  Widget _circle(IconData icon, String label, VoidCallback onTap) {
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
          child: Icon(icon, size: 20, color: _C.text),
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _circle(Icons.chevron_left, 'Back to library',
              () => Navigator.maybePop(context)),
          if (_error == null)
            _circle(
              _playerHidden ? Icons.headphones : Icons.headset_off_outlined,
              _playerHidden ? 'Show audio player' : 'Hide audio player',
              () => setState(() => _playerHidden = !_playerHidden),
            ),
        ],
      ),
    );
  }

  Widget _titleBlock() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 28,
              height: 1.1,
              letterSpacing: -0.28,
              color: _C.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(_meta, style: const TextStyle(fontSize: 12, color: _C.muted)),
        ],
      ),
    );
  }

  // ---------- player ----------

  Widget _playerCard() {
    final double grow = _p(0.14, 0.6, Curves.easeOut);
    final bool canPlay = _canPlay;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _C.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _C.divider),
        ),
        child: Column(
          children: [
            _waveform(grow),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(_fmt(_pos),
                    style: const TextStyle(
                        fontSize: 12,
                        color: _C.muted,
                        fontFeatures: [FontFeature.tabularFigures()])),
                Text(_fmt(_duration),
                    style: const TextStyle(
                        fontSize: 12,
                        color: _C.muted,
                        fontFeatures: [FontFeature.tabularFigures()])),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _skipButton(false),
                const SizedBox(width: 22),
                Semantics(
                  button: true,
                  label: _playing ? 'Pause' : 'Play',
                  child: _Pressable(
                    onTap: _togglePlay,
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 250),
                      opacity: canPlay ? 1 : 0.4,
                      child: Container(
                        width: 60,
                        height: 60,
                        decoration: const BoxDecoration(
                            color: _C.text, shape: BoxShape.circle),
                        child: Center(
                          child: AnimatedIcon(
                            icon: AnimatedIcons.play_pause,
                            progress: _playC,
                            size: 28,
                            color: _C.bg,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 22),
                _skipButton(true),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                _chip(_speedLabels[_speedIdx], true, _cycleSpeed),
                _chip('Skip silence', _skipSilence, _toggleSilence),
                _chip('Loop', _loopOn, _toggleLoop),
              ],
            ),
            if (_audioNote != null) ...[
              const SizedBox(height: 8),
              Text(_audioNote!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12, color: _C.error)),
            ],
          ],
        ),
      ),
    );
  }

  Widget _skipButton(bool forward) {
    final icon = Icon(Icons.replay, size: 28, color: _C.textSecondary);
    return Semantics(
      button: true,
      label: forward ? 'Forward 15 seconds' : 'Back 15 seconds',
      child: _Pressable(
        onTap: () => _skip(forward ? 15 : -15),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Stack(
            alignment: Alignment.center,
            children: [
              forward
                  ? Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.rotationY(math.pi),
                      child: icon,
                    )
                  : icon,
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Text('15',
                    style: TextStyle(
                        fontSize: 8,
                        fontWeight: FontWeight.w600,
                        color: _C.textSecondary)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, bool on, VoidCallback onTap, {double height = 40}) {
    return _Pressable(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: on ? _C.accent2 : _C.divider),
        ),
        child: AnimatedDefaultTextStyle(
          duration: const Duration(milliseconds: 250),
          style: TextStyle(
              fontSize: 13, color: on ? _C.accent : _C.textSecondary),
          child: Text(label),
        ),
      ),
    );
  }

  Widget _waveform(double grow) {
    final double frac = _duration > 0 ? (_pos / _duration).clamp(0.0, 1.0) : 0;
    return LayoutBuilder(builder: (context, c) {
      final double w = c.maxWidth;
      void seekAt(double dx) {
        if (_duration > 0 && _canPlay) _seek(dx / w * _duration);
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => seekAt(d.localPosition.dx),
        onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
        child: SizedBox(
          height: 40,
          width: w,
          child: CustomPaint(
            painter: _WavePainter(bars: _bars, progress: frac, grow: grow),
          ),
        ),
      );
    });
  }

  // ---------- transcript ----------

  Widget _transcript() {
    final int cur = _cur;
    final String q = _query.text.trim().toLowerCase();

    return ListView.builder(
      controller: _scroll,
      physics: const BouncingScrollPhysics(),
      // Extra bottom space equal to the keyboard height so the last segment
      // can still be scrolled into view while the keyboard is open.
      padding: EdgeInsets.fromLTRB(
          20, 18, 20, 16 + MediaQuery.of(context).viewInsets.bottom),
      itemCount: _segs.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) return _enter(0.28, _topRow(q));
        final _S s = _segs[i - 1];
        final double delay = 0.32 + math.min(i - 1, 4) * 0.06;
        return _enter(delay, _segment(s, cur, q));
      },
    );
  }

  Widget _topRow(String q) {
    int matches = 0;
    if (q.isNotEmpty) {
      for (final w in _flat) {
        if (_clean(w.t).contains(q)) matches++;
      }
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (_hasConf)
                _chip('Confidence view', _conf,
                    () => setState(() => _conf = !_conf),
                    height: 36)
              else
                Text('${_segs.length} segments · $_wordCount words',
                    style: const TextStyle(fontSize: 12, color: _C.muted)),
            ],
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _searchOpen
                ? Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Container(
                      height: 44,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: _C.card,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: _C.divider),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.search, size: 18, color: _C.muted),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              controller: _query,
                              autofocus: true,
                              onChanged: (_) => setState(() {}),
                              style: const TextStyle(
                                  color: _C.text, fontSize: 14),
                              cursorColor: _C.accent,
                              decoration: const InputDecoration(
                                isCollapsed: true,
                                border: InputBorder.none,
                                hintText: 'Search in transcript',
                                hintStyle: TextStyle(color: _C.muted),
                              ),
                            ),
                          ),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            child: Text(
                              q.isEmpty ? '' : '$matches found',
                              key: ValueKey<int>(matches),
                              style: const TextStyle(
                                  fontSize: 12, color: _C.muted),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }

  Widget _segment(_S s, int cur, String q) {
    final bool active = cur >= 0 &&
        cur >= s.words.first.flat &&
        cur <= s.words.last.flat;

    return Padding(
      key: s.key,
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: s.color.withOpacity(active ? 0.28 : 0.18),
                ),
                child: Text(s.ini,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: s.color)),
              ),
              const SizedBox(width: 10),
              Text(s.name,
                  style: TextStyle(
                      fontWeight: FontWeight.w500, color: s.color)),
              const SizedBox(width: 10),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _seek(s.start),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 32),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  child: Text(_fmt(s.start),
                      style:
                          const TextStyle(fontSize: 12, color: _C.muted)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.only(left: 40),
            child: Wrap(
              children: s.words.map((w) => _wordWidget(w, cur, q)).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _wordWidget(_W w, int cur, String q) {
    final bool isCur = w.flat == cur;
    final bool hl = _highlighted.contains(w.flat);
    final bool hit = q.isNotEmpty && _clean(w.t).contains(q);
    final bool lowShown = w.low && _conf && _hasConf;

    Color bg = Colors.transparent;
    if (isCur) {
      bg = _C.accent.withOpacity(0.30);
    } else if (hit) {
      bg = _C.accent.withOpacity(0.18);
    } else if (hl) {
      bg = _C.s2.withOpacity(0.25);
    }

    return GestureDetector(
      onTap: () => _seek(w.start),
      onLongPress: _highlightTool
          ? () => setState(() {
                if (!_highlighted.remove(w.flat)) _highlighted.add(w.flat);
              })
          : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 2),
        margin: const EdgeInsets.only(right: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          w.t,
          style: TextStyle(
            fontSize: 15,
            height: 1.7,
            color: _C.text,
            decoration:
                lowShown ? TextDecoration.underline : TextDecoration.none,
            decorationStyle: TextDecorationStyle.dotted,
            decorationColor: _C.s2,
            decorationThickness: 1.6,
          ),
        ),
      ),
    );
  }

  // ---------- toolbar ----------

  Widget _toolbar() {
    Widget tool(IconData icon, String label, VoidCallback onTap,
        {bool on = false}) {
      return Semantics(
        button: true,
        label: label,
        selected: on,
        child: _Pressable(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: on ? _C.accent.withOpacity(0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(24),
            ),
            child: Icon(icon, size: 20, color: on ? _C.accent : _C.textSecondary),
          ),
        ),
      );
    }

    return Container(
      height: 68 + MediaQuery.of(context).padding.bottom,
      padding: EdgeInsets.fromLTRB(
          10, 0, 10, 8 + MediaQuery.of(context).padding.bottom),
      decoration: const BoxDecoration(
        color: _C.secondaryBg,
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: [
          tool(Icons.search, 'Search in transcript', () {
            setState(() {
              _searchOpen = !_searchOpen;
              if (!_searchOpen) _query.clear();
            });
            if (_scroll.hasClients) {
              _scroll.animateTo(0,
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOut);
            }
          }, on: _searchOpen),
          tool(Icons.edit_outlined, 'Edit transcript', () async {
            // Sends the jobId so the editor opens THIS transcription.
            final saved = await Navigator.pushNamed(
                context, TranscriptPage.editorRoute,
                arguments: _args);
            if (saved == true) _reload();
          }),
          tool(Icons.file_download_outlined, 'Export transcript', () {
            Navigator.pushNamed(context, TranscriptPage.exportRoute,
                arguments: _args);
          }),
        ],
      ),
    );
  }
}

// ---------- painters / widgets ----------

class _WavePainter extends CustomPainter {
  final List<double> bars;
  final double progress;
  final double grow;

  const _WavePainter({
    required this.bars,
    required this.progress,
    required this.grow,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final int n = bars.length;
    final double slot = size.width / n;
    final Paint paint = Paint();

    for (int i = 0; i < n; i++) {
      final double pos = i / n;
      final double g = ((grow * 1.5) - pos * 0.5).clamp(0.0, 1.0);
      final double h = math.max(3.0, math.min(size.height, bars[i] * g));
      paint.color = pos < progress ? _C.accent : _C.divider;
      final double x = slot * i + slot / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
              center: Offset(x, size.height / 2), width: 3, height: h),
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _WavePainter o) =>
      o.progress != progress || o.grow != grow;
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
        scale: _down ? 0.94 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}