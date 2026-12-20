import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Verbal onboarding: four feature slides, then the Terms and Agreement.
///
/// Slides (only things the app really does):
///  1. Record live or import audio / video (up to 25 MB per file).
///  2. Background queue: progress, pause, retry, "ready" notifications.
///  3. Replay and fix: tap a timestamp to hear it, change speed, edit the text
///     with find and replace and filler removal.
///  4. Export and share: TXT, DOCX, PDF, SRT, VTT, JSON.
///  5. Terms and Agreement: scrollable text with a checkbox. "Agree and
///     continue" stays disabled until the box is ticked. Skip jumps here.
///
/// Saved in shared_preferences: `onboarding_completed` and `terms_version`.
/// Use [Onbording.isDone] at start-up to decide whether to show this page:
///
///   final done = await Onbording.isDone();
///   initialRoute: done ? '/login' : '/onboarding'
///
/// Raise [termsVersion] when you change the terms to show them again.
///
/// Needs: shared_preferences.
class Onbording extends StatefulWidget {
  const Onbording({super.key});

  /// Route opened after the terms are accepted. Change to match your router.
  static const String nextRoute = '/login';

  /// Bump this when the terms change; users then see them again.
  static const String termsVersion = '1.0';

  /// Shown at the top of the terms.
  static const String termsUpdated = 'November 26, 2026';

  /// Replace with your real support address before release.
  static const String supportEmail = 'support@yourdomain.com';

  /// True when onboarding finished and the current terms were accepted.
  static Future<bool> isDone() async {
    final p = await SharedPreferences.getInstance();
    return (p.getBool('onboarding_completed') ?? false) &&
        p.getString('terms_version') == termsVersion;
  }

  @override
  State<Onbording> createState() => _OnbordingState();
}

class _OnbordingState extends State<Onbording> with TickerProviderStateMixin {
  static const Color _bg = Color(0xFF171916);
  static const Color _accent = Color(0xFFA7B77A);
  static const Color _text = Color(0xFFF1EFE5);
  static const Color _textSecondary = Color(0xFFA6A79D);
  static const Color _divider = Color(0xFF383B33);

  static const List<_Slide> _slides = [
    _Slide(
      title: 'Record or import.',
      body:
          'Record a conversation live, or import audio and video files (MP3, M4A, WAV, MP4, WebM and more), up to 25 MB each.',
    ),
    _Slide(
      title: 'Transcribed in the background.',
      body:
          'Files wait in a queue and are transcribed one at a time. Follow the progress, pause or retry, and get a notification when each one is ready.',
    ),
    _Slide(
      title: 'Replay it. Fix it.',
      body:
          'Tap any timestamp to hear that moment and change the speed. Then correct the text in the editor with find and replace and one-tap filler removal.',
    ),
    _Slide(
      title: 'Export and share.',
      body:
          'Save any transcript as TXT, Word, PDF, SRT, VTT or JSON, choose what to include, preview it, and share it.',
    ),
  ];

  /// Feature slides plus the terms page.
  static int get _pageCount => _slides.length + 1;

  final PageController _pageController = PageController();
  late final AnimationController _intro; // first-load entrance
  late final AnimationController _loop; // looping motion
  late final AnimationController _exit; // fade out when leaving
  int _index = 0;
  bool _accepted = false;

  bool get _onTerms => _index == _slides.length;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..forward();
    _loop = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..repeat();
    _exit = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    _intro.dispose();
    _loop.dispose();
    _exit.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    if (!_accepted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_completed', true);
    await prefs.setString('terms_version', Onbording.termsVersion);

    await _exit.forward();
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, Onbording.nextRoute);
  }

  void _goToTerms() {
    _pageController.animateToPage(
      _slides.length,
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeOutCubic,
    );
  }

  void _next() {
    if (_onTerms) {
      _finish();
    } else {
      _pageController.nextPage(
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutCubic,
      );
    }
  }

  double get _page {
    if (_pageController.hasClients &&
        _pageController.position.haveDimensions) {
      return _pageController.page ?? _index.toDouble();
    }
    return _index.toDouble();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnimatedBuilder(
        animation: _exit,
        builder: (context, child) =>
            Opacity(opacity: 1 - _exit.value, child: child),
        child: SafeArea(
          child: Column(
            children: [
              _topBar(),
              Expanded(
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: _pageCount,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (context, i) {
                    if (i == _slides.length) {
                      return AnimatedBuilder(
                        animation: _pageController,
                        builder: (context, _) {
                          final double v =
                              (1 - (_page - i).abs()).clamp(0.0, 1.0);
                          return Opacity(
                            opacity: v,
                            child: Transform.translate(
                              offset: Offset((1 - v) * 40, 0),
                              child: _TermsView(
                                accepted: _accepted,
                                onChanged: (x) =>
                                    setState(() => _accepted = x),
                              ),
                            ),
                          );
                        },
                      );
                    }
                    return AnimatedBuilder(
                      animation: Listenable.merge(
                          [_pageController, _intro, _loop]),
                      builder: (context, _) {
                        final double delta = _page - i; // -1..1
                        // Visibility 0..1: 1 when this slide is centred.
                        double v = (1 - delta.abs()).clamp(0.0, 1.0);
                        // First slide also waits for the intro timeline.
                        if (i == 0) v = math.min(v, _intro.value);
                        return _SlideView(
                          slide: _slides[i],
                          index: i,
                          visibility: v,
                          delta: delta,
                          loop: _loop.value,
                        );
                      },
                    );
                  },
                ),
              ),
              _bottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 12, 12, 0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'Verbal',
            style: TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 24,
              color: _text,
            ),
          ),
          AnimatedOpacity(
            duration: const Duration(milliseconds: 250),
            opacity: _onTerms ? 0 : 1,
            child: IgnorePointer(
              ignoring: _onTerms,
              child: TextButton(
                onPressed: _goToTerms,
                style: TextButton.styleFrom(
                  minimumSize: const Size(56, 44),
                  foregroundColor: _textSecondary,
                ),
                child: const Text('Skip'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final bool enabled = !_onTerms || _accepted;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
      child: Column(
        children: [
          // Dots follow the live scroll position.
          AnimatedBuilder(
            animation: _pageController,
            builder: (context, _) {
              final double page = _page;
              return Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(_pageCount, (i) {
                  final double t = (1 - (page - i).abs()).clamp(0.0, 1.0);
                  return Container(
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    width: 8 + 20 * t,
                    height: 8,
                    decoration: BoxDecoration(
                      color: Color.lerp(_divider, _accent, t),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  );
                }),
              );
            },
          ),
          const SizedBox(height: 22),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: ElevatedButton(
              onPressed: enabled ? _next : null,
              style: ElevatedButton.styleFrom(
                backgroundColor: _text,
                foregroundColor: _bg,
                disabledBackgroundColor: _text.withOpacity(0.18),
                disabledForegroundColor: _bg.withOpacity(0.45),
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 24),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.4),
                          end: Offset.zero,
                        ).animate(anim),
                        child: child,
                      ),
                    ),
                    child: Text(
                      _onTerms ? 'Agree and continue' : 'Next',
                      key: ValueKey<bool>(_onTerms),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  AnimatedSlide(
                    duration: const Duration(milliseconds: 250),
                    offset: Offset(_onTerms ? 0.15 : 0, 0),
                    child: Icon(
                        _onTerms ? Icons.check : Icons.arrow_forward,
                        size: 20),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Slide {
  final String title;
  final String body;
  const _Slide({required this.title, required this.body});
}

/// Maps visibility [v] (0..1) to a 0..1 progress for one element that
/// should animate between [start] and [end].
double _stage(double v, double start, double end,
    [Curve curve = Curves.easeOutCubic]) {
  return curve.transform(((v - start) / (end - start)).clamp(0.0, 1.0));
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

// =====================================================================
// Feature slide
// =====================================================================

class _SlideView extends StatelessWidget {
  final _Slide slide;
  final int index;
  final double visibility;
  final double delta;
  final double loop;

  const _SlideView({
    required this.slide,
    required this.index,
    required this.visibility,
    required this.delta,
    required this.loop,
  });

  @override
  Widget build(BuildContext context) {
    final double v = visibility;
    final double titleP = _stage(v, 0.55, 0.90);
    final double bodyP = _stage(v, 0.65, 1.00);

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 6,
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: _C.secondaryBg,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: _C.divider),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // Hills shift sideways with the swipe (parallax).
                  CustomPaint(painter: _HillsPainter(shift: delta * -60)),
                  // Illustration drifts slightly faster than the page.
                  Transform.translate(
                    offset: Offset(delta * -40, 0),
                    child: Center(
                      // Scales down on short screens instead of overflowing.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: _illustration(index, v),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 28),
          Expanded(
            flex: 4,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Opacity(
                      opacity: titleP,
                      child: Transform.translate(
                        offset: Offset(0, (1 - titleP) * 16),
                        child: Text(
                          slide.title,
                          style: const TextStyle(
                            fontFamily: 'Newsreader',
                            fontFamilyFallback: ['Georgia', 'serif'],
                            fontSize: 34,
                            height: 1.12,
                            letterSpacing: -0.4,
                            color: _C.text,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Opacity(
                      opacity: bodyP,
                      child: Transform.translate(
                        offset: Offset(0, (1 - bodyP) * 16),
                        child: Text(
                          slide.body,
                          style: const TextStyle(
                            fontSize: 15,
                            height: 1.5,
                            color: _C.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _illustration(int i, double v) {
    switch (i) {
      case 0:
        return _RecordImportIllustration(v: v, loop: loop);
      case 1:
        return _QueueIllustration(v: v, loop: loop);
      case 2:
        return _ReplayEditIllustration(v: v, loop: loop);
      default:
        return _ExportIllustration(v: v, loop: loop);
    }
  }
}

// ---------- Slide 1: record live or import ----------

class _RecordImportIllustration extends StatelessWidget {
  final double v;
  final double loop;
  const _RecordImportIllustration({required this.v, required this.loop});

  static const List<String> _formats = ['MP3', 'M4A', 'WAV', 'MP4', 'WEBM'];

  @override
  Widget build(BuildContext context) {
    const int count = 17;
    final double center = (count - 1) / 2;

    // Elapsed seconds for the recording timer.
    final int secs = 768 + (loop * 12).floor();
    final String timer =
        '${(secs ~/ 60).toString().padLeft(2, '0')}:${(secs % 60).toString().padLeft(2, '0')}';

    final double pillP = _stage(v, 0.45, 0.80);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 96,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: List.generate(count, (k) {
              final double dist = (k - center).abs() / center;
              final double grow = _stage(
                  v, 0.05 + dist * 0.25, 0.45 + dist * 0.25, Curves.easeOutBack);
              final double motion =
                  0.55 + 0.45 * math.sin(loop * 2 * math.pi - k * 0.6);
              final double env = 1 - dist * 0.55;
              final double h = 10 + 82 * env * motion * grow.clamp(0.0, 1.1);
              return Container(
                width: 6,
                height: h,
                margin: const EdgeInsets.symmetric(horizontal: 2.5),
                decoration: BoxDecoration(
                  color: _C.accent,
                  borderRadius: BorderRadius.circular(3),
                ),
              );
            }),
          ),
        ),
        const SizedBox(height: 18),
        Opacity(
          opacity: pillP,
          child: Transform.translate(
            offset: Offset(0, (1 - pillP) * 10),
            child: _Pill(text: 'Recording · $timer', leadingDot: true, loop: loop),
          ),
        ),
        const SizedBox(height: 18),
        Opacity(
          opacity: _stage(v, 0.55, 0.85),
          child: const Text('or import audio and video',
              style: TextStyle(fontSize: 12, color: _C.muted)),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (int k = 0; k < _formats.length; k++)
              Builder(builder: (context) {
                final double p =
                    _stage(v, 0.60 + k * 0.05, 0.90 + k * 0.02, Curves.easeOutBack);
                return Opacity(
                  opacity: p.clamp(0.0, 1.0),
                  child: Transform.scale(
                    scale: 0.7 + 0.3 * p.clamp(0.0, 1.1),
                    child: Container(
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      height: 26,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _C.card,
                        borderRadius: BorderRadius.circular(13),
                        border: Border.all(color: _C.divider),
                      ),
                      child: Text(_formats[k],
                          style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _C.textSecondary)),
                    ),
                  ),
                );
              }),
          ],
        ),
      ],
    );
  }
}

// ---------- Slide 2: background queue ----------

class _QueueIllustration extends StatelessWidget {
  final double v;
  final double loop;
  const _QueueIllustration({required this.v, required this.loop});

  @override
  Widget build(BuildContext context) {
    Widget row(int i, String title, String status, int kind) {
      final double p = _stage(v, 0.08 + i * 0.18, 0.46 + i * 0.18);
      final bool running = kind < 2;
      return Opacity(
        opacity: p,
        child: Transform.translate(
          offset: Offset(0, (1 - p) * 22),
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _C.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _C.divider),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 26,
                  height: 26,
                  child: running
                      ? const CircularProgressIndicator(
                          strokeWidth: 2.5, color: _C.accent)
                      : Container(
                          decoration: BoxDecoration(
                            color: _C.accent.withOpacity(0.16),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.check,
                              size: 15, color: _C.accent),
                        ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title,
                          style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _C.text)),
                      const SizedBox(height: 2),
                      Text(status,
                          style: const TextStyle(
                              fontSize: 11, color: _C.muted)),
                      if (running) ...[
                        const SizedBox(height: 7),
                        _Bar(
                          value: kind == 0 ? 0.42 * p : null,
                          sweep: kind == 1 ? loop : null,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final double pill = _stage(v, 0.78, 1.0, Curves.easeOutBack);

    return SizedBox(
      width: 290,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          row(0, 'Team meeting.m4a', 'Uploading · 42%', 0),
          row(1, 'Lecture 04.mp4', 'Transcribing speech', 1),
          row(2, 'Client interview.mp3', 'Ready to read', 2),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.scale(
              alignment: Alignment.centerLeft,
              scale: pill.clamp(0.0, 1.15),
              child: Opacity(
                opacity: pill.clamp(0.0, 1.0),
                child: const _Pill(text: 'Transcript ready'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- Slide 3: replay and edit ----------

class _ReplayEditIllustration extends StatelessWidget {
  final double v;
  final double loop;
  const _ReplayEditIllustration({required this.v, required this.loop});

  @override
  Widget build(BuildContext context) {
    final double a = _stage(v, 0.05, 0.45);
    final double b = _stage(v, 0.25, 0.65);
    final double c = _stage(v, 0.45, 0.85);

    // Highlight pulses between 0.15 and 0.45 opacity.
    final double hl = 0.30 + 0.15 * math.sin(loop * 2 * math.pi);
    final double progress = 0.25 + 0.5 * loop;
    final bool caretOn = loop < 0.5;

    return SizedBox(
      width: 290,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Player strip: play, position, speed.
          Opacity(
            opacity: a,
            child: Transform.translate(
              offset: Offset(0, (1 - a) * 20),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: _C.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _C.divider),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: const BoxDecoration(
                          color: _C.accent, shape: BoxShape.circle),
                      child: const Icon(Icons.play_arrow,
                          size: 20, color: _C.bg),
                    ),
                    const SizedBox(width: 12),
                    Expanded(child: _Bar(value: progress)),
                    const SizedBox(width: 12),
                    Container(
                      height: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _C.accent.withOpacity(0.16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text('1.5×',
                          style: TextStyle(fontSize: 11, color: _C.accent)),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // Tap a timestamp, the highlighted words follow the audio.
          Opacity(
            opacity: b,
            child: Transform.translate(
              offset: Offset((1 - b) * -40, 0),
              child: _Bubble(
                who: 'Maria · 07:24',
                whoColor: _C.accent,
                child: Text.rich(
                  TextSpan(
                    style:
                        const TextStyle(fontSize: 14, color: _C.textSecondary),
                    children: [
                      const TextSpan(text: 'Keep the contingency at '),
                      TextSpan(
                        text: 'ten percent',
                        style: TextStyle(
                          color: _C.text,
                          backgroundColor: _C.accent.withOpacity(hl),
                        ),
                      ),
                      const TextSpan(text: ' until quotes are final.'),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          // Editing a segment.
          Opacity(
            opacity: c,
            child: Transform.translate(
              offset: Offset((1 - c) * 40, 0),
              child: _Bubble(
                who: 'Editing · 08:02',
                whoColor: _C.sand,
                borderColor: _C.accent2,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Flexible(
                      child: Text(
                        "I'll send the revised forecast by Friday.",
                        style:
                            TextStyle(fontSize: 14, color: _C.textSecondary),
                      ),
                    ),
                    const SizedBox(width: 2),
                    Opacity(
                      opacity: caretOn ? 1 : 0,
                      child: Container(
                          width: 2, height: 16, color: _C.accent),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------- Slide 4: export and share ----------

class _ExportIllustration extends StatelessWidget {
  final double v;
  final double loop;
  const _ExportIllustration({required this.v, required this.loop});

  static const List<String> _formats = [
    'TXT', 'DOCX', 'PDF', 'SRT', 'VTT', 'JSON'
  ];

  @override
  Widget build(BuildContext context) {
    final double prev = _stage(v, 0.50, 0.88);
    final double share = _stage(v, 0.78, 1.0, Curves.easeOutBack);
    // The highlighted format moves along the row.
    final int active = (loop * _formats.length).floor() % _formats.length;

    return SizedBox(
      width: 290,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (int i = 0; i < _formats.length; i++)
                Builder(builder: (context) {
                  final double p = _stage(
                      v, 0.05 + i * 0.07, 0.40 + i * 0.07, Curves.easeOutBack);
                  final bool on = i == active;
                  return Opacity(
                    opacity: p.clamp(0.0, 1.0),
                    child: Transform.scale(
                      scale: 0.6 + 0.4 * p.clamp(0.0, 1.1),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        width: 84,
                        height: 38,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: on ? _C.accent : _C.card,
                          borderRadius: BorderRadius.circular(19),
                          border: Border.all(
                              color: on ? _C.accent : _C.divider),
                        ),
                        child: Text(_formats[i],
                            style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: on ? _C.bg : _C.text)),
                      ),
                    ),
                  );
                }),
            ],
          ),
          const SizedBox(height: 16),
          Opacity(
            opacity: prev,
            child: Transform.translate(
              offset: Offset(0, (1 - prev) * 20),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _C.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _C.divider),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Client interview',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _C.text)),
                    const SizedBox(height: 2),
                    const Text('Preview',
                        style: TextStyle(fontSize: 11, color: _C.muted)),
                    const SizedBox(height: 8),
                    _line('[00:00]', 'Welcome, thanks for joining.'),
                    const SizedBox(height: 4),
                    _line('[00:21]', 'Keep the contingency at ten percent.'),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.scale(
              alignment: Alignment.centerLeft,
              scale: share.clamp(0.0, 1.15),
              child: Opacity(
                opacity: share.clamp(0.0, 1.0),
                child: const _Pill(text: 'Ready to share'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _line(String ts, String text) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(ts,
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: _C.accent)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: _C.textSecondary)),
          ),
        ],
      );
}

// =====================================================================
// Terms and Agreement
// =====================================================================

class _TermsSection {
  final String heading;
  final String body;
  const _TermsSection(this.heading, this.body);
}

const List<_TermsSection> _terms = [
  _TermsSection('1. Acceptance',
      'By using Verbal you agree to these terms. If you do not agree, please do not use the app.'),
  _TermsSection('2. What Verbal does',
      'Verbal lets you record audio or import audio and video files and turns the speech into text. You can read the transcript, replay the audio, edit the text, export it in several formats and delete it.'),
  _TermsSection('3. Your account',
      'You sign in with an email address and password through Firebase Authentication. Give correct details, keep your password private, and remember that you are responsible for what happens under your account.'),
  _TermsSection('4. Recording and consent',
      'Laws about recording people differ from place to place. Only record or import audio when you have the right to do so and, where the law requires it, the consent of everyone in the recording. You are responsible for how you use recordings and transcripts.'),
  _TermsSection('5. How your files are processed',
      'To make a transcript, the audio file is sent over an encrypted connection to a third-party speech-to-text service (Groq Whisper). The service returns the text, and Verbal saves it on your device together with a copy of the audio. Do not import content you are not allowed to share with that service.'),
  _TermsSection('6. Accuracy',
      'Transcripts are produced automatically. They can contain mistakes, missing words or a wrongly detected language, and timestamps may be slightly off. Check anything important before you rely on it. Verbal does not give legal, medical or professional advice.'),
  _TermsSection('7. File limits and availability',
      'Each file can be up to 25 MB. Transcription needs an internet connection and depends on a third-party service, so it may be slow, limited or unavailable at times. Features may change or be removed.'),
  _TermsSection('8. Acceptable use',
      'Do not use Verbal for anything unlawful, to record or expose people without a lawful basis, to infringe anyone\'s rights, or to disrupt or misuse the app or the services it relies on.'),
  _TermsSection('9. Your content',
      'You keep ownership of your recordings and transcripts. You allow Verbal to process them only as needed to provide the features you use: uploading for transcription, saving, editing and exporting.'),
  _TermsSection('10. Your data and deleting it',
      'Audio and transcripts are stored on your device. You can delete a file and its transcript from the Queue, delete all transcripts from your Profile, or delete your account. Files you export or share leave the app and are no longer under its control.'),
  _TermsSection('11. No warranty and limit of liability',
      'Verbal is provided "as is", without promises that it will be error-free or always available. To the extent the law allows, its developers are not liable for lost data, lost recordings or decisions made from a transcript.'),
  _TermsSection('12. Changes',
      'These terms may change. When they do, you will be asked to accept the new version. Continuing to use Verbal means you accept the current version.'),
];

class _TermsView extends StatefulWidget {
  final bool accepted;
  final ValueChanged<bool> onChanged;
  const _TermsView({required this.accepted, required this.onChanged});

  @override
  State<_TermsView> createState() => _TermsViewState();
}

class _TermsViewState extends State<_TermsView> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Terms and Agreement',
              style: TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 32,
                height: 1.1,
                letterSpacing: -0.3,
                color: _C.text,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              'Please read before you start. Version ${Onbording.termsVersion} · Updated ${Onbording.termsUpdated}',
              style: const TextStyle(fontSize: 12, color: _C.muted),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: _C.secondaryBg,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: _C.divider),
              ),
              clipBehavior: Clip.antiAlias,
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  children: [
                    for (final s in _terms) ...[
                      Text(s.heading,
                          style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: _C.text)),
                      const SizedBox(height: 4),
                      Text(s.body,
                          style: const TextStyle(
                              fontSize: 13,
                              height: 1.5,
                              color: _C.textSecondary)),
                      const SizedBox(height: 16),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            label: 'I have read and agree to the Terms and Agreement',
            checked: widget.accepted,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => widget.onChanged(!widget.accepted),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Row(
                  children: [
                    const SizedBox(width: 4),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: widget.accepted ? _C.accent : Colors.transparent,
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(
                            color: widget.accepted ? _C.accent : _C.muted,
                            width: 1.6),
                      ),
                      child: widget.accepted
                          ? const Icon(Icons.check, size: 17, color: _C.bg)
                          : null,
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Text(
                        'I have read and agree to the Terms and Agreement.',
                        style: TextStyle(fontSize: 13, color: _C.text),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// =====================================================================
// Shared pieces
// =====================================================================

/// Progress bar. [value] 0..1 for a fixed fill, or [sweep] 0..1 (looping)
/// for a sliding segment.
class _Bar extends StatelessWidget {
  final double? value;
  final double? sweep;
  const _Bar({this.value, this.sweep});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 4,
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
                  widthFactor: (value ?? 0).clamp(0.0, 1.0),
                  child: Container(color: _C.accent),
                ),
            ],
          );
        }),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  final String? who;
  final Color? whoColor;
  final Color? borderColor;
  final Widget child;
  const _Bubble(
      {this.who, this.whoColor, this.borderColor, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: borderColor ?? _C.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (who != null) ...[
            Text(
              who!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: whoColor,
              ),
            ),
            const SizedBox(height: 4),
          ],
          child,
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final bool leadingDot;
  final double loop;
  const _Pill({required this.text, this.leadingDot = false, this.loop = 0});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _C.accent.withOpacity(0.16),
        borderRadius: BorderRadius.circular(13),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leadingDot) ...[
            Opacity(
              opacity: 0.4 + 0.6 * (0.5 + 0.5 * math.sin(loop * 2 * math.pi * 2)),
              child: Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  color: _C.error,
                  shape: BoxShape.circle,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Text(
            text,
            style: const TextStyle(fontSize: 12, color: _C.accent),
          ),
        ],
      ),
    );
  }
}

/// Hill silhouettes drawn wider than the card so [shift] can slide them.
class _HillsPainter extends CustomPainter {
  final double shift;
  const _HillsPainter({required this.shift});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width * 1.4;
    final double h = size.height;
    canvas.save();
    canvas.translate(shift - size.width * 0.2, 0);

    final Path far = Path()
      ..moveTo(0, h * 0.66)
      ..lineTo(w * 0.17, h * 0.54)
      ..lineTo(w * 0.34, h * 0.63)
      ..lineTo(w * 0.54, h * 0.46)
      ..lineTo(w * 0.74, h * 0.62)
      ..lineTo(w * 0.91, h * 0.53)
      ..lineTo(w, h * 0.58)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(far, Paint()..color = const Color(0x993A4033));

    canvas.translate(shift * 0.6, 0); // near layer moves a bit more

    final Path near = Path()
      ..moveTo(0, h * 0.79)
      ..lineTo(w * 0.23, h * 0.70)
      ..lineTo(w * 0.43, h * 0.76)
      ..lineTo(w * 0.66, h * 0.66)
      ..lineTo(w * 0.86, h * 0.76)
      ..lineTo(w, h * 0.72)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(near, Paint()..color = const Color(0xFF2A2F25));

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _HillsPainter old) => old.shift != shift;
}