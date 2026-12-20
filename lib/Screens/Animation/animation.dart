import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Verbal splash screen.
///
/// Timeline (about 4.6 s):
///  0.0s  backdrop fades in, hills rise from the bottom (parallax)
///  0.3s  sound-wave bars grow in one by one, glow ring pulses behind them
///  1.2s  "Verbal" reveals letter by letter
///  1.8s  tagline fades up, loading line starts filling
///  4.0s  everything fades out, then navigates to the login/register route
///
/// The wave keeps moving the whole time on a separate looping controller.
class AnimationPage extends StatefulWidget {
  const AnimationPage({super.key});

  /// Route opened when the animation finishes. Change to match your router.
  static const String nextRoute = '/wrapper';

  @override
  State<AnimationPage> createState() => _AnimationPageState();
}

class _AnimationPageState extends State<AnimationPage>
    with TickerProviderStateMixin {
  // Palette from the design system.
  static const Color _bg = Color(0xFF171916);
  static const Color _accent = Color(0xFFA7B77A);
  static const Color _text = Color(0xFFF1EFE5);
  static const Color _textSecondary = Color(0xFFA6A79D);
  static const Color _divider = Color(0xFF383B33);

  static const int _barCount = 15;
  static const String _name = 'Verbal';

  late final AnimationController _intro; // one-shot timeline
  late final AnimationController _wave; // looping wave motion
  late final AnimationController _exit; // fade out before navigating

  late final Animation<double> _hillsRise;
  late final Animation<double> _taglineFade;
  late final Animation<double> _taglineSlide;
  late final Animation<double> _loader;
  late final Animation<double> _glow;
  late final Animation<double> _exitFade;

  @override
  void initState() {
    super.initState();

    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4000),
    );
    _wave = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
    _exit = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );

    _hillsRise = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.0, 0.45, curve: Curves.easeOutCubic),
    );
    _glow = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.05, 0.40, curve: Curves.easeOut),
    );
    _taglineFade = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.45, 0.65, curve: Curves.easeOut),
    );
    _taglineSlide = Tween<double>(begin: 12, end: 0).animate(
      CurvedAnimation(
        parent: _intro,
        curve: const Interval(0.45, 0.65, curve: Curves.easeOutCubic),
      ),
    );
    _loader = CurvedAnimation(
      parent: _intro,
      curve: const Interval(0.45, 1.0, curve: Curves.easeInOutCubic),
    );
    _exitFade = Tween<double>(begin: 1, end: 0).animate(
      CurvedAnimation(parent: _exit, curve: Curves.easeIn),
    );

    _run();
  }

  Future<void> _run() async {
    await _intro.forward();
    if (!mounted) return;
    await _exit.forward();
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, AnimationPage.nextRoute);
  }

  @override
  void dispose() {
    _intro.dispose();
    _wave.dispose();
    _exit.dispose();
    super.dispose();
  }

  /// Height factor (0..1) of bar [i], combining entrance and looping motion.
  double _barFactor(int i) {
    final double center = (_barCount - 1) / 2;
    final double envelope = 1 - ((i - center).abs() / center) * 0.6;

    // Staggered entrance, centre bars first.
    final double delay = ((i - center).abs() / center) * 0.10;
    final double enter = Curves.easeOutBack
        .transform(((_intro.value - 0.05 - delay) / 0.22).clamp(0.0, 1.0));

    // Looping wave, travelling left to right.
    final double phase = _wave.value * 2 * math.pi - i * 0.6;
    final double motion = 0.58 + 0.42 * math.sin(phase);

    return (0.10 + 0.90 * envelope * motion * enter).clamp(0.08, 1.05);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: AnimatedBuilder(
        animation: Listenable.merge([_intro, _wave, _exit]),
        builder: (context, _) {
          return Opacity(
            opacity: _exitFade.value,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Hills rise from the bottom.
                CustomPaint(painter: _HillsPainter(progress: _hillsRise.value)),

                SafeArea(
                  child: Column(
                    children: [
                      const Spacer(flex: 5),

                      // Wave with glow ring behind it.
                      SizedBox(
                        height: 150,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            _GlowRing(
                              strength: _glow.value,
                              pulse: _wave.value,
                            ),
                            Semantics(
                              label: 'Animated sound wave',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: List.generate(_barCount, (i) {
                                  return Container(
                                    width: 6,
                                    height: 96 * _barFactor(i),
                                    margin: const EdgeInsets.symmetric(
                                        horizontal: 3),
                                    decoration: BoxDecoration(
                                      color: _accent,
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  );
                                }),
                              ),
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 18),

                      // Wordmark, letter by letter.
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(_name.length, (i) {
                          final double start = 0.28 + i * 0.045;
                          final double p = Curves.easeOutCubic.transform(
                            ((_intro.value - start) / 0.14).clamp(0.0, 1.0),
                          );
                          return Opacity(
                            opacity: p,
                            child: Transform.translate(
                              offset: Offset(0, (1 - p) * 18),
                              child: Text(
                                _name[i],
                                style: const TextStyle(
                                  fontFamily: 'Newsreader',
                                  fontFamilyFallback: ['Georgia', 'serif'],
                                  fontSize: 56,
                                  height: 1,
                                  letterSpacing: -0.6,
                                  color: _text,
                                ),
                              ),
                            ),
                          );
                        }),
                      ),

                      const SizedBox(height: 12),

                      // Tagline.
                      Opacity(
                        opacity: _taglineFade.value,
                        child: Transform.translate(
                          offset: Offset(0, _taglineSlide.value),
                          child: const Text(
                            'Every word, remembered.',
                            style: TextStyle(
                              fontSize: 14,
                              color: _textSecondary,
                            ),
                          ),
                        ),
                      ),

                      const Spacer(flex: 5),

                      // Loading line.
                      Opacity(
                        opacity: _taglineFade.value,
                        child: SizedBox(
                          width: 198,
                          height: 3,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: Stack(
                              children: [
                                Container(color: _divider),
                                FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: _loader.value,
                                  child: Container(color: _accent),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 72),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Soft pulsing halo behind the wave.
class _GlowRing extends StatelessWidget {
  final double strength; // 0..1 fade in
  final double pulse; // 0..1 looping

  const _GlowRing({required this.strength, required this.pulse});

  @override
  Widget build(BuildContext context) {
    final double s = 0.92 + 0.08 * math.sin(pulse * 2 * math.pi);
    return Opacity(
      opacity: strength * 0.7,
      child: Transform.scale(
        scale: s,
        child: Container(
          width: 240,
          height: 150,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(75),
            gradient: const RadialGradient(
              colors: [Color(0x30A7B77A), Color(0x00A7B77A)],
            ),
          ),
        ),
      ),
    );
  }
}

/// Two layered hill silhouettes. [progress] 0 pushes them below the screen,
/// 1 puts them in place; the near layer moves a little further for parallax.
class _HillsPainter extends CustomPainter {
  final double progress;
  const _HillsPainter({required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Rect rect = Offset.zero & size;

    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            const Color(0x00171916),
            Color.fromRGBO(91, 98, 80, 0.55 * progress),
          ],
        ).createShader(rect),
    );

    final double farShift = (1 - progress) * h * 0.18;
    final double nearShift = (1 - progress) * h * 0.30;

    final Path far = Path()
      ..moveTo(0, h * 0.83 + farShift)
      ..lineTo(w * 0.20, h * 0.76 + farShift)
      ..lineTo(w * 0.38, h * 0.82 + farShift)
      ..lineTo(w * 0.62, h * 0.72 + farShift)
      ..lineTo(w * 0.82, h * 0.80 + farShift)
      ..lineTo(w, h * 0.76 + farShift)
      ..lineTo(w, h + farShift)
      ..lineTo(0, h + farShift)
      ..close();
    canvas.drawPath(far, Paint()..color = const Color(0x8C3A4033));

    final Path near = Path()
      ..moveTo(0, h * 0.90 + nearShift)
      ..lineTo(w * 0.23, h * 0.84 + nearShift)
      ..lineTo(w * 0.44, h * 0.89 + nearShift)
      ..lineTo(w * 0.67, h * 0.82 + nearShift)
      ..lineTo(w * 0.87, h * 0.88 + nearShift)
      ..lineTo(w, h * 0.86 + nearShift)
      ..lineTo(w, h + nearShift)
      ..lineTo(0, h + nearShift)
      ..close();
    canvas.drawPath(near, Paint()..color = const Color(0xE623271F));
  }

  @override
  bool shouldRepaint(covariant _HillsPainter old) => old.progress != progress;
}