import 'dart:async';
import 'dart:math' as math;

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

/// Forgot password: sends a Firebase password-reset email.
///
/// - Enter your email and tap "Send reset link". The email is validated first;
///   an invalid address shakes the form and shows a message.
/// - Success: the page swaps to "Check your inbox" with the address, a
///   Resend button (30 second cooldown, so nobody spams the service),
///   "Use a different email" and "Back to sign in".
/// - The link is only sent when an account exists for that email. If there is
///   none, the page shows "No account found with that email" and sends nothing.
///   (This needs "Email enumeration protection" to be OFF in the Firebase
///   console, see the note at the bottom of this comment.)
/// - Clear messages for no internet, too many attempts and other errors.
/// - If you open it with an email as the route argument, the field is
///   pre-filled:  Navigator.pushNamed(context, '/forgot-password',
///   arguments: emailController.text.trim());
///
/// Register:  '/forgot-password': (_) => const ForgotPasswordPage()
///
/// Needs: firebase_auth (Firebase already initialised in main()).
/// The email text and the reset page are set in the Firebase console under
/// Authentication > Templates > Password reset.
///
/// IMPORTANT: Firebase console > Authentication > Settings > User actions >
/// turn OFF "Email enumeration protection". While it is ON, Firebase hides
/// whether an email exists and never reports user-not-found, so this page could
/// not tell the user that the account does not exist.
class ForgotPasswordPage extends StatefulWidget {
  const ForgotPasswordPage({super.key});

  /// Where "Back to sign in" goes when there is nothing to pop.
  static const String loginRoute = '/login';

  @override
  State<ForgotPasswordPage> createState() => _ForgotPasswordPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color accent2 = Color(0xFF89966A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

class _ForgotPasswordPageState extends State<ForgotPasswordPage>
    with TickerProviderStateMixin {
  static const int _cooldownSeconds = 30;

  final TextEditingController _email = TextEditingController();
  late final AnimationController _intro;
  late final AnimationController _shake;
  Timer? _timer;

  bool _loading = false;
  bool _sent = false;
  String? _error;
  String _sentTo = '';
  int _cooldown = 0;
  bool _argsRead = false;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    )..forward();
    _shake = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_argsRead) return;
    _argsRead = true;
    final args = ModalRoute.of(context)?.settings.arguments;
    if (args is String && args.trim().isNotEmpty) {
      _email.text = args.trim();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _intro.dispose();
    _shake.dispose();
    super.dispose();
  }

  // ---------- logic ----------

  bool _validEmail(String s) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s);

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _cooldown = _cooldownSeconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      setState(() => _cooldown--);
      if (_cooldown <= 0) t.cancel();
    });
  }

  /// Returns null when the reset email was sent, otherwise a message for the
  /// user. Firebase only sends the email when the account exists, so nothing
  /// is sent to an address that has no account.
  Future<String?> _request(String email) async {
    try {
      await FirebaseAuth.instance
          .sendPasswordResetEmail(email: email.trim().toLowerCase());
      return null;
    } on FirebaseAuthException catch (e) {
      switch (e.code) {
        case 'user-not-found':
          return 'No account found with that email.';
        case 'invalid-email':
          return 'Enter a valid email';
        case 'network-request-failed':
          return 'No internet connection. Check it and try again.';
        case 'too-many-requests':
          return 'Too many attempts. Please wait a while and try again.';
        case 'user-disabled':
          return 'This account has been disabled.';
        default:
          return 'Could not send the email. Please try again.';
      }
    } catch (_) {
      return 'Could not send the email. Please try again.';
    }
  }

  Future<void> _send() async {
    if (_loading) return;
    FocusScope.of(context).unfocus();

    final email = _email.text.trim();
    if (!_validEmail(email)) {
      setState(() => _error = 'Enter a valid email');
      _shake.forward(from: 0);
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    final String? problem = await _request(email);
    if (!mounted) return;

    if (problem != null) {
      setState(() {
        _loading = false;
        _error = problem;
      });
      _shake.forward(from: 0);
      return;
    }

    setState(() {
      _loading = false;
      _sent = true;
      _sentTo = email;
    });
    _startCooldown();
  }

  Future<void> _resend() async {
    if (_loading || _cooldown > 0) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    final String? problem = await _request(_sentTo);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = problem;
    });
    if (problem == null) {
      _startCooldown();
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: const Text('Reset link sent again',
              style: TextStyle(color: _C.text)),
          backgroundColor: _C.card,
          behavior: SnackBarBehavior.floating,
        ));
    }
  }

  void _useDifferentEmail() {
    _timer?.cancel();
    setState(() {
      _sent = false;
      _error = null;
      _cooldown = 0;
    });
  }

  void _backToLogin() {
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      Navigator.pushReplacementNamed(context, ForgotPasswordPage.loginRoute);
    }
  }

  // ---------- animation helpers ----------

  Widget _enter(double start, Widget child) {
    return AnimatedBuilder(
      animation: _intro,
      builder: (context, _) {
        final double p = Curves.easeOutCubic
            .transform(((_intro.value - start) / 0.4).clamp(0.0, 1.0));
        return Opacity(
          opacity: p,
          child: Transform.translate(
              offset: Offset(0, (1 - p) * 20), child: child),
        );
      },
    );
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight - 36),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _enter(
                    0.00,
                    Semantics(
                      label: 'Back',
                      button: true,
                      child: _Pressable(
                        onTap: _backToLogin,
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: _C.card,
                            shape: BoxShape.circle,
                            border: Border.all(color: _C.divider),
                          ),
                          child: const Icon(Icons.arrow_back,
                              size: 20, color: _C.text),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 36),
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 380),
                    switchInCurve: Curves.easeOutCubic,
                    transitionBuilder: (child, anim) => FadeTransition(
                      opacity: anim,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, 0.06),
                          end: Offset.zero,
                        ).animate(anim),
                        child: child,
                      ),
                    ),
                    child: _sent ? _sentView() : _formView(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------- form ----------

  Widget _formView() {
    return Column(
      key: const ValueKey('form'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _enter(0.08, _iconBubble(Icons.lock_reset_outlined)),
        const SizedBox(height: 22),
        _enter(
          0.14,
          const Text(
            'Forgot your password?',
            style: TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 34,
              height: 1.1,
              letterSpacing: -0.4,
              color: _C.text,
            ),
          ),
        ),
        const SizedBox(height: 10),
        _enter(
          0.20,
          const Text(
            'Enter the email you signed up with and we will send you a link to choose a new password.',
            style: TextStyle(fontSize: 15, height: 1.5, color: _C.textSecondary),
          ),
        ),
        const SizedBox(height: 28),
        _enter(
          0.28,
          AnimatedBuilder(
            animation: _shake,
            builder: (context, child) => Transform.translate(
              offset: Offset(
                  math.sin(_shake.value * math.pi * 6) *
                      (1 - _shake.value) *
                      10,
                  0),
              child: child,
            ),
            child: _Field(
              controller: _email,
              error: _error,
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
              onSubmitted: (_) => _send(),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _enter(
          0.36,
          _PrimaryButton(
            label: 'Send reset link',
            loading: _loading,
            onTap: _send,
          ),
        ),
        const SizedBox(height: 8),
        _enter(
          0.42,
          Center(
            child: TextButton(
              onPressed: _backToLogin,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: _C.accent,
              ),
              child: const Text('Back to sign in',
                  style: TextStyle(fontSize: 14)),
            ),
          ),
        ),
      ],
    );
  }

  // ---------- success ----------

  Widget _sentView() {
    final bool waiting = _cooldown > 0;
    final String resendLabel = waiting
        ? 'Resend in 0:${_cooldown.toString().padLeft(2, '0')}'
        : 'Resend link';

    return Column(
      key: const ValueKey('sent'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 600),
          curve: Curves.easeOutBack,
          builder: (context, t, child) => Transform.scale(
            scale: t.clamp(0.0, 1.1),
            alignment: Alignment.centerLeft,
            child: child,
          ),
          child: _iconBubble(Icons.mark_email_read_outlined),
        ),
        const SizedBox(height: 22),
        const Text(
          'Check your inbox',
          style: TextStyle(
            fontFamily: 'Newsreader',
            fontFamilyFallback: ['Georgia', 'serif'],
            fontSize: 34,
            height: 1.1,
            letterSpacing: -0.4,
            color: _C.text,
          ),
        ),
        const SizedBox(height: 10),
        Text.rich(
          TextSpan(
            style: const TextStyle(
                fontSize: 15, height: 1.5, color: _C.textSecondary),
            children: [
              const TextSpan(text: 'We sent a password reset link to '),
              TextSpan(
                text: _sentTo,
                style: const TextStyle(
                    color: _C.text, fontWeight: FontWeight.w600),
              ),
              const TextSpan(
                  text:
                      '. It can take a minute. Check your spam folder too.'),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          alignment: Alignment.topLeft,
          child: _error == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Text(_error!,
                      style:
                          const TextStyle(fontSize: 13, color: _C.error)),
                ),
        ),
        const SizedBox(height: 28),
        _PrimaryButton(
          label: 'Back to sign in',
          onTap: _backToLogin,
        ),
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            TextButton(
              onPressed: (waiting || _loading) ? null : _resend,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: _C.accent,
                disabledForegroundColor: _C.muted,
              ),
              child: _loading
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: _C.accent),
                    )
                  : Text(resendLabel, style: const TextStyle(fontSize: 14)),
            ),
            TextButton(
              onPressed: _useDifferentEmail,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                foregroundColor: _C.textSecondary,
              ),
              child: const Text('Use a different email',
                  style: TextStyle(fontSize: 14)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _iconBubble(IconData icon) => Container(
        width: 64,
        height: 64,
        decoration: BoxDecoration(
          color: _C.accent.withOpacity(0.16),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, size: 30, color: _C.accent),
      );
}

// ---------- widgets ----------

class _Field extends StatefulWidget {
  final TextEditingController controller;
  final String? error;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  const _Field({
    required this.controller,
    this.error,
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
        ? _C.error
        : focused
            ? _C.accent2
            : _C.divider;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Email',
            style: TextStyle(fontSize: 13, color: _C.textSecondary)),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          height: 52,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: _C.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border, width: focused ? 1.5 : 1),
          ),
          child: Row(
            children: [
              Icon(Icons.mail_outline,
                  size: 20, color: focused ? _C.accent : _C.muted),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focus,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.send,
                  autofillHints: const [AutofillHints.email],
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  cursorColor: _C.accent,
                  style: const TextStyle(fontSize: 15, color: _C.text),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    hintText: 'you@example.com',
                    hintStyle: TextStyle(color: _C.muted),
                    isCollapsed: true,
                  ),
                ),
              ),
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
                  child: Text(widget.error!,
                      style:
                          const TextStyle(fontSize: 12, color: _C.error)),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  final String label;
  final bool loading;
  final VoidCallback onTap;
  const _PrimaryButton(
      {required this.label, required this.onTap, this.loading = false});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: ElevatedButton(
        onPressed: loading ? null : onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: _C.text,
          foregroundColor: _C.bg,
          disabledBackgroundColor: _C.text.withOpacity(0.85),
          disabledForegroundColor: _C.bg,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          child: loading
              ? const SizedBox(
                  key: ValueKey('spin'),
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                      strokeWidth: 2.5, color: _C.bg),
                )
              : Text(label,
                  key: const ValueKey('label'),
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600)),
        ),
      ),
    );
  }
}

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
        scale: _down ? 0.94 : 1,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}