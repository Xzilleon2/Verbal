import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Shown after the user taps the reset link in their email.
class ResetPasswordPage extends StatefulWidget {
  const ResetPasswordPage({super.key});

  /// Where the page goes when the user finishes or gives up.
  static const String loginRoute = '/login';

  @override
  State<ResetPasswordPage> createState() => _ResetPasswordPageState();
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

class _ResetPasswordPageState extends State<ResetPasswordPage>
    with TickerProviderStateMixin {
  final TextEditingController _password = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  late final AnimationController _intro;
  late final AnimationController _shake;

  bool _loading = false;
  bool _done = false;
  String? _error;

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
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    _intro.dispose();
    _shake.dispose();
    super.dispose();
  }

  // ---------- logic ----------

  void _fail(String message) {
    setState(() {
      _loading = false;
      _error = message;
    });
    _shake.forward(from: 0);
  }

  void _clearError() {
    if (_error != null) setState(() => _error = null);
  }

  Future<void> _save() async {
    if (_loading) return;
    FocusScope.of(context).unfocus();

    if (_password.text.length < 6) {
      _fail('Password must be at least 6 characters');
      return;
    }
    if (_password.text != _confirm.text) {
      _fail('Passwords do not match');
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final auth = Supabase.instance.client.auth;
      await auth.updateUser(UserAttributes(password: _password.text));
      await auth.signOut();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _done = true;
      });
    } on AuthException catch (e) {
      if (mounted) _fail(e.message);
    } catch (_) {
      if (mounted) _fail('Something went wrong. Please try again.');
    }
  }

  /// The reset link signed the user in, so leaving must sign them out.
  Future<void> _backToLogin() async {
    if (_loading) return;
    if (!_done) {
      try {
        await Supabase.instance.client.auth
            .signOut(scope: SignOutScope.local);
      } catch (_) {}
    }
    if (!mounted) return;
    Navigator.of(context).pushNamedAndRemoveUntil(
        ResetPasswordPage.loginRoute, (_) => false);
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _backToLogin();
      },
      child: Scaffold(
        backgroundColor: _C.bg,
        resizeToAvoidBottomInset: true,
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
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
                  child: _done ? _doneView() : _formView(),
                ),
              ],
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
        _enter(0.08, _iconBubble(Icons.key_outlined)),
        const SizedBox(height: 22),
        _enter(0.14, _title('Choose a new password')),
        const SizedBox(height: 10),
        _enter(0.20, _subtitle('Use at least 6 characters.')),
        const SizedBox(height: 28),
        _enter(
          0.28,
          _PasswordField(
            label: 'New password',
            controller: _password,
            action: TextInputAction.next,
            onChanged: (_) => _clearError(),
          ),
        ),
        const SizedBox(height: 16),
        _enter(
          0.34,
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
            child: _PasswordField(
              label: 'Confirm password',
              controller: _confirm,
              error: _error,
              action: TextInputAction.done,
              onChanged: (_) => _clearError(),
              onSubmitted: (_) => _save(),
            ),
          ),
        ),
        const SizedBox(height: 22),
        _enter(
          0.40,
          _PrimaryButton(
            label: 'Save password',
            loading: _loading,
            onTap: _save,
          ),
        ),
        const SizedBox(height: 8),
        _enter(
          0.46,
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

  Widget _doneView() {
    return Column(
      key: const ValueKey('done'),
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
          child: _iconBubble(Icons.check_rounded),
        ),
        const SizedBox(height: 22),
        _title('Password updated'),
        const SizedBox(height: 10),
        _subtitle('Sign in with your new password to continue.'),
        const SizedBox(height: 28),
        _PrimaryButton(label: 'Back to sign in', onTap: _backToLogin),
      ],
    );
  }

  // ---------- shared pieces ----------

  Widget _title(String text) => Text(
        text,
        style: const TextStyle(
          fontFamily: 'Newsreader',
          fontFamilyFallback: ['Georgia', 'serif'],
          fontSize: 34,
          height: 1.1,
          letterSpacing: -0.4,
          color: _C.text,
        ),
      );

  Widget _subtitle(String text) => Text(
        text,
        style: const TextStyle(
            fontSize: 15, height: 1.5, color: _C.textSecondary),
      );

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

class _PasswordField extends StatefulWidget {
  final String label;
  final TextEditingController controller;
  final String? error;
  final TextInputAction action;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  const _PasswordField({
    required this.label,
    required this.controller,
    required this.action,
    this.error,
    this.onChanged,
    this.onSubmitted,
  });

  @override
  State<_PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<_PasswordField> {
  final FocusNode _focus = FocusNode();
  bool _hidden = true;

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
        Text(widget.label,
            style: const TextStyle(fontSize: 13, color: _C.textSecondary)),
        const SizedBox(height: 6),
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          height: 52,
          padding: const EdgeInsets.only(left: 16, right: 4),
          decoration: BoxDecoration(
            color: _C.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border, width: focused ? 1.5 : 1),
          ),
          child: Row(
            children: [
              Icon(Icons.lock_outline,
                  size: 20, color: focused ? _C.accent : _C.muted),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focus,
                  obscureText: _hidden,
                  textInputAction: widget.action,
                  autofillHints: const [AutofillHints.newPassword],
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: widget.onChanged,
                  onSubmitted: widget.onSubmitted,
                  cursorColor: _C.accent,
                  style: const TextStyle(fontSize: 15, color: _C.text),
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    isCollapsed: true,
                  ),
                ),
              ),
              IconButton(
                tooltip: _hidden ? 'Show password' : 'Hide password',
                onPressed: () => setState(() => _hidden = !_hidden),
                icon: Icon(
                  _hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 20,
                  color: _C.muted,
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
                      style: const TextStyle(fontSize: 12, color: _C.error)),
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