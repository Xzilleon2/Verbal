import 'dart:math' as math;


import 'package:flutter/material.dart';
import 'package:verbal/Services/auth.dart';
import 'package:verbal/Services/app_data.dart';
import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:firebase_auth/firebase_auth.dart' show FirebaseAuthException;
import 'package:verbal/Models/user.dart';

/// Verbal sign in / create account page.
///
/// Animations:
/// - Staggered entrance: wordmark, title, toggle, fields, button, socials.
/// - Sliding pill indicator on the Sign in / Create account toggle.
/// - Title and subtitle cross-fade; the name field expands and collapses.
/// - Forgot-password link and terms checkbox swap with a fade.
/// - Field borders animate on focus; error messages expand in.
/// - Form shakes on invalid input.
/// - Button morphs: label, spinner, check mark. Then the page fades out and
///   navigates to [nextRoute].
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  /// Route opened after a successful sign in or registration.
  static const String nextRoute = '/home';

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> with TickerProviderStateMixin {
  static const Color _bg = Color(0xFF171916);
  static const Color _card = Color(0xFF292C25);
  static const Color _accent = Color(0xFFA7B77A);
  static const Color _accent2 = Color(0xFF89966A);
  static const Color _text = Color(0xFFF1EFE5);
  static const Color _textSecondary = Color(0xFFA6A79D);
  static const Color _muted = Color(0xFF92968A);
  static const Color _divider = Color(0xFF383B33);
  static const Color _error = Color(0xFFE0907A);

  late final AnimationController _intro;
  late final AnimationController _shake;
  late final AnimationController _exit;

  final TextEditingController _name = TextEditingController();
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();

  final AuthService _authService = AuthService();

  bool _register = false;
  bool _obscure = true;
  bool _terms = true;
  bool _loading = false;
  bool _success = false;

  String? _nameError;
  String? _emailError;
  String? _passwordError;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..forward();
    _shake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _exit = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 350),
    );
  }

  @override
  void dispose() {
    _intro.dispose();
    _shake.dispose();
    _exit.dispose();
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  // ---------- logic ----------

  void _setMode(bool register) {
    if (_register == register || _loading) return;
    setState(() {
      _register = register;
      _nameError = _emailError = _passwordError = null;
    });
  }

  bool _validate() {
    String? nameErr;
    String? emailErr;
    String? passErr;

    if (_register && _name.text.trim().isEmpty) {
      nameErr = 'Enter your name';
    }
    final email = _email.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      emailErr = 'Enter a valid email';
    }
    if (_password.text.length < 8) {
      passErr = 'Use at least 8 characters';
    }

    setState(() {
      _nameError = nameErr;
      _emailError = emailErr;
      _passwordError = passErr;
    });

    return nameErr == null && emailErr == null && passErr == null;
  }

  // Login / Signup submission
  Future<void> _submit() async {
    if (_loading) return;

    FocusScope.of(context).unfocus();

    // Validate terms and conditions
    if (_register && !_terms) {
      _shake.forward(from: 0);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please agree to the Terms and Privacy Policy.'),
        ),
      );
      return;
    }

    // Validate input fields
    if (!_validate()) {
      _shake.forward(from: 0);
      return;
    }

    setState(() => _loading = true);

    try {
      final User? user = _register
          ? await _authService.registerWithEmailAndPassword(
              _email.text.trim(),
              _password.text,
              displayName: _name.text.trim(),
            )
          : await _authService.signInWithEmailAndPassword(
              _email.text.trim(),
              _password.text,
            );

      if (!mounted) return;

      if (user == null) {
        throw Exception('Authentication returned no user.');
      }

      // Load the user's profile and recordings into AppData.
      final fb.User? firebaseUser = fb.FirebaseAuth.instance.currentUser;
      if (firebaseUser != null) {
        try {
          await AppData.instance.loadAfterLogin(
            firebaseUser,
            name: _register ? _name.text.trim() : null,
          );
        } catch (_) {
          // Best effort. The app still works from local data.
        }
      }
      if (!mounted) return;

      // Success animation
      setState(() => _success = true);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!mounted) return;

      // Exit animation
      await _exit.forward();
      if (!mounted) return;

      Navigator.pushReplacementNamed(context, LoginPage.nextRoute);
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;

      setState(() => _loading = false);
      _shake.forward(from: 0);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_authErrorMessage(e)),
          backgroundColor: _error,
        ),
      );
    } catch (e) {
      if (!mounted) return;

      setState(() => _loading = false);
      _shake.forward(from: 0);

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Something went wrong. Please try again.'),
        ),
      );
    }
  }

  // Friendly messages instead of raw Firebase text
  String _authErrorMessage(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'That email address looks invalid.';
      case 'user-not-found':
      case 'wrong-password':
      case 'invalid-credential':
        return 'Incorrect email or password.';
      case 'user-disabled':
        return 'This account has been disabled.';
      case 'email-already-in-use':
        return 'An account already exists for that email.';
      case 'weak-password':
        return 'Please choose a stronger password.';
      case 'too-many-requests':
        return 'Too many attempts. Please try again later.';
      case 'network-request-failed':
        return 'Network error. Check your connection.';
      default:
        return e.message ?? 'Authentication failed. Please try again.';
    }
  }

  // ---------- animation helpers ----------

  /// Entrance progress for an element between [start] and [end] (0..1).
  double _stage(double start, double end) => Curves.easeOutCubic
      .transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, double end, Widget child) {
    final double p = _stage(start, end);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 22), child: child),
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      resizeToAvoidBottomInset: true,
      body: AnimatedBuilder(
        animation: Listenable.merge([_intro, _shake, _exit]),
        builder: (context, _) {
          final double shakeDx = math.sin(_shake.value * math.pi * 6) *
              10 *
              (1 - _shake.value);

          return Opacity(
            opacity: 1 - _exit.value,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // Faint hills at the bottom.
                Opacity(
                  opacity: _stage(0.0, 0.5),
                  child: CustomPaint(painter: _HillsPainter()),
                ),
                SafeArea(
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _enter(
                          0.0,
                          0.30,
                          const Center(
                            child: Text(
                              'Verbal',
                              style: TextStyle(
                                fontFamily: 'Newsreader',
                                fontFamilyFallback: ['Georgia', 'serif'],
                                fontSize: 24,
                                color: _text,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 28),

                        // Title and subtitle cross-fade on mode change.
                        _enter(0.08, 0.40, _heading()),
                        const SizedBox(height: 22),

                        _enter(0.18, 0.50, _toggle()),
                        const SizedBox(height: 20),

                        Transform.translate(
                          offset: Offset(shakeDx, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Name field expands in register mode.
                              AnimatedSize(
                                duration: const Duration(milliseconds: 320),
                                curve: Curves.easeOutCubic,
                                alignment: Alignment.topCenter,
                                child: AnimatedSwitcher(
                                  duration: const Duration(milliseconds: 250),
                                  child: _register
                                      ? Padding(
                                          key: const ValueKey('name'),
                                          padding: const EdgeInsets.only(
                                              bottom: 14),
                                          child: _Field(
                                            controller: _name,
                                            label: 'Full name',
                                            hint: 'Alex Rivera',
                                            icon: Icons.person_outline,
                                            error: _nameError,
                                            textInputAction:
                                                TextInputAction.next,
                                            onChanged: (_) {
                                              if (_nameError != null) {
                                                setState(
                                                    () => _nameError = null);
                                              }
                                            },
                                          ),
                                        )
                                      : const SizedBox(
                                          key: ValueKey('noname'),
                                          width: double.infinity,
                                        ),
                                ),
                              ),
                              _enter(
                                0.28,
                                0.60,
                                _Field(
                                  controller: _email,
                                  label: 'Email',
                                  hint: 'you@example.com',
                                  icon: Icons.mail_outline,
                                  keyboardType: TextInputType.emailAddress,
                                  error: _emailError,
                                  textInputAction: TextInputAction.next,
                                  onChanged: (_) {
                                    if (_emailError != null) {
                                      setState(() => _emailError = null);
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(height: 14),
                              _enter(
                                0.36,
                                0.68,
                                _Field(
                                  controller: _password,
                                  label: 'Password',
                                  hint: 'At least 8 characters',
                                  icon: Icons.lock_outline,
                                  obscure: _obscure,
                                  error: _passwordError,
                                  textInputAction: TextInputAction.done,
                                  onSubmitted: (_) => _submit(),
                                  onChanged: (_) {
                                    if (_passwordError != null) {
                                      setState(() => _passwordError = null);
                                    }
                                  },
                                  trailing: IconButton(
                                    tooltip: _obscure
                                        ? 'Show password'
                                        : 'Hide password',
                                    onPressed: () =>
                                        setState(() => _obscure = !_obscure),
                                    icon: AnimatedSwitcher(
                                      duration:
                                          const Duration(milliseconds: 200),
                                      child: Icon(
                                        _obscure
                                            ? Icons.visibility_outlined
                                            : Icons.visibility_off_outlined,
                                        key: ValueKey<bool>(_obscure),
                                        color: _textSecondary,
                                        size: 20,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Forgot password (login) / terms (register).
                        AnimatedSize(
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutCubic,
                          alignment: Alignment.topCenter,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 250),
                            child: _register ? _termsRow() : _forgotRow(),
                          ),
                        ),

                        const SizedBox(height: 6),
                        _enter(0.46, 0.78, _submitButton()),

                        const SizedBox(height: 22),

                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------- pieces ----------

  Widget _heading() {
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.15),
            end: Offset.zero,
          ).animate(anim),
          child: child,
        ),
      ),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        children: [...previous, if (current != null) current],
      ),
      child: Column(
        key: ValueKey<bool>(_register),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _register ? 'Create your account' : 'Welcome back',
            style: const TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 36,
              height: 1.1,
              letterSpacing: -0.4,
              color: _text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _register
                ? 'Start with 60 free minutes every month.'
                : 'Sign in to pick up where you left off.',
            style: const TextStyle(color: _textSecondary, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _toggle() {
    return Container(
      height: 56,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: _divider),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          return Stack(
            children: [
              AnimatedAlign(
                duration: const Duration(milliseconds: 320),
                curve: Curves.easeOutCubic,
                alignment:
                    _register ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  width: c.maxWidth / 2,
                  height: double.infinity,
                  decoration: BoxDecoration(
                    color: _text,
                    borderRadius: BorderRadius.circular(24),
                  ),
                ),
              ),
              Row(
                children: [
                  _toggleLabel('Sign in', !_register, () => _setMode(false)),
                  _toggleLabel(
                      'Create account', _register, () => _setMode(true)),
                ],
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _toggleLabel(String text, bool on, VoidCallback onTap) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Center(
          child: AnimatedDefaultTextStyle(
            duration: const Duration(milliseconds: 250),
            style: TextStyle(
              fontSize: 14,
              fontWeight: on ? FontWeight.w600 : FontWeight.w400,
              color: on ? _bg : _textSecondary,
            ),
            child: Text(text),
          ),
        ),
      ),
    );
  }

  Widget _forgotRow() {
    return Align(
      key: const ValueKey('forgot'),
      alignment: Alignment.centerRight,
      child: TextButton(
        onPressed: () {
          Navigator.pushReplacementNamed(context, '/forgot-password');
        },
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          foregroundColor: _accent,
        ),
        child: const Text('Forgot password?', style: TextStyle(fontSize: 13)),
      ),
    );
  }

  Widget _termsRow() {
    return Padding(
      key: const ValueKey('terms'),
      padding: const EdgeInsets.only(top: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => setState(() => _terms = !_terms),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: _terms ? _accent : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                  border: Border.all(
                    color: _terms ? _accent : _accent2,
                    width: 1.5,
                  ),
                ),
                child: AnimatedScale(
                  duration: const Duration(milliseconds: 200),
                  scale: _terms ? 1 : 0,
                  curve: Curves.easeOutBack,
                  child: const Icon(Icons.check, size: 15, color: _bg),
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'I agree to the Terms and Privacy Policy. Recordings are encrypted.',
                  style: TextStyle(color: _textSecondary, fontSize: 13),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _submitButton() {
    final bool done = _success;
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: ElevatedButton(
        onPressed: _loading ? null : _submit,
        style: ElevatedButton.styleFrom(
          backgroundColor: done ? _accent : _text,
          disabledBackgroundColor: done ? _accent : _text,
          foregroundColor: _bg,
          disabledForegroundColor: _bg,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(28),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24),
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 250),
          transitionBuilder: (child, anim) => ScaleTransition(
            scale: anim,
            child: FadeTransition(opacity: anim, child: child),
          ),
          child: done
              ? const Icon(Icons.check, key: ValueKey('done'), size: 26)
              : _loading
                  ? const SizedBox(
                      key: ValueKey('loading'),
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: _bg,
                      ),
                    )
                  : Row(
                      key: ValueKey<bool>(_register),
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _register ? 'Create account' : 'Sign in',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Icon(Icons.arrow_forward, size: 20),
                      ],
                    ),
        ),
      ),
    );
  }
}

/// Text field with animated focus border and expanding error message.
class _Field extends StatefulWidget {
  final TextEditingController controller;
  final String label;
  final String hint;
  final IconData icon;
  final bool obscure;
  final String? error;
  final Widget? trailing;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  const _Field({
    required this.controller,
    required this.label,
    required this.hint,
    required this.icon,
    this.obscure = false,
    this.error,
    this.trailing,
    this.keyboardType,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
  });

  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool hasError = widget.error != null;
    final bool focused = _focus.hasFocus;
    final Color border = hasError
        ? _LoginPageState._error
        : focused
            ? _LoginPageState._accent2
            : _LoginPageState._divider;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.label,
          style: const TextStyle(
            fontSize: 13,
            color: _LoginPageState._textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          height: 52,
          padding: const EdgeInsets.only(left: 16, right: 4),
          decoration: BoxDecoration(
            color: _LoginPageState._card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border, width: focused ? 1.5 : 1),
          ),
          child: Row(
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Icon(
                  widget.icon,
                  key: ValueKey<bool>(focused),
                  size: 20,
                  color: focused
                      ? _LoginPageState._accent
                      : _LoginPageState._muted,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focus,
                  obscureText: widget.obscure,
                  keyboardType: widget.keyboardType,
                  textInputAction: widget.textInputAction,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  cursorColor: _LoginPageState._accent,
                  style: const TextStyle(
                    fontSize: 15,
                    color: _LoginPageState._text,
                  ),
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: widget.hint,
                    hintStyle: const TextStyle(color: _LoginPageState._muted),
                    isCollapsed: true,
                  ),
                ),
              ),
              if (widget.trailing != null) widget.trailing!,
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          alignment: Alignment.topLeft,
          child: hasError
              ? Padding(
                  padding: const EdgeInsets.only(top: 6, left: 4),
                  child: Text(
                    widget.error!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: _LoginPageState._error,
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _HillsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;

    final Path far = Path()
      ..moveTo(0, h * 0.90)
      ..lineTo(w * 0.22, h * 0.85)
      ..lineTo(w * 0.42, h * 0.89)
      ..lineTo(w * 0.66, h * 0.83)
      ..lineTo(w * 0.86, h * 0.88)
      ..lineTo(w, h * 0.86)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(far, Paint()..color = const Color(0x4D3A4033));

    final Path near = Path()
      ..moveTo(0, h * 0.95)
      ..lineTo(w * 0.25, h * 0.91)
      ..lineTo(w * 0.48, h * 0.94)
      ..lineTo(w * 0.70, h * 0.90)
      ..lineTo(w * 0.90, h * 0.94)
      ..lineTo(w, h * 0.92)
      ..lineTo(w, h)
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(near, Paint()..color = const Color(0x8023271F));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}