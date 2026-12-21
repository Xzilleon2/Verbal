import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:verbal/Controllers/user_controller.dart';
import 'package:verbal/Models/User/user.dart' as model;
import 'package:verbal/Services/Auth/auth.dart';
import 'package:verbal/Services/transcription_queue.dart';

/// Verbal profile screen.
///
/// Reads from the [UserController] (the local copy of the profile row):
/// - Name, email, initials, signed-in state.
/// - Edit name goes through `UserController.updateName` (database + local copy).
///
/// Asked from the [AuthController] (Supabase Auth, not stored in the profile):
/// - "Email verified" status and sending the verification email.
/// - Whether the account has a password (for "Change password").
/// - Sign out and delete account.
/// - "Change password" opens the forgot-password page, which emails a 6-digit
///   code and asks for the code and the new password.
///
/// Stats come from the queue. Routes used: '/login', '/forgot-password'.
class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  static const String loginRoute = '/login';
  static const String forgotRoute = '/forgot-password';

  @override
  State<ProfilePage> createState() => _ProfilePageState();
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

class _ProfilePageState extends State<ProfilePage>
    with TickerProviderStateMixin {
  final TranscriptQueue _queue = TranscriptQueue.instance;
  late final UserController _users;

  late final AnimationController _intro;
  bool _busy = false;

  /// Local user object (null when nobody is signed in / not loaded yet).
  model.User? get _user => _users.user;

  /// Supabase Auth actions and status (verified, has a password).
  AuthController get _auth => context.read<AuthController>();

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 1500))
      ..forward();
    _users = context.read<UserController>();
    _queue.addListener(_refresh);
    _users.addListener(_refresh);
    _queue.ensureLoaded();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _queue.removeListener(_refresh);
    _users.removeListener(_refresh);
    _intro.dispose();
    super.dispose();
  }

  // ---------- derived ----------

  String get _name => _user?.name ?? 'Guest';

  String get _initials => _user?.initials ?? '?';

  int get _transcripts => _queue.completed.length;

  double get _minutes {
    double s = 0;
    for (final j in _queue.completed) {
      s += j.durationSec ?? 0;
    }
    return s / 60;
  }

  int get _bytes {
    int b = 0;
    for (final j in _queue.transcripts) {
      b += j.sizeBytes;
    }
    return b;
  }

  String _size(int bytes) {
    final mb = bytes / 1048576;
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(1)} GB';
    if (mb >= 10) return '${mb.round()} MB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  bool get _verified => _auth.isEmailVerified;

  bool get _hasPassword => _auth.hasPassword;

  // ---------- helpers ----------

  double _p(double start, double end, [Curve curve = Curves.easeOutCubic]) =>
      curve.transform(((_intro.value - start) / (end - start)).clamp(0.0, 1.0));

  Widget _enter(double start, Widget child) {
    final p = _p(start, start + 0.35);
    return Opacity(
      opacity: p,
      child: Transform.translate(offset: Offset(0, (1 - p) * 22), child: child),
    );
  }

  void _toast(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(
        backgroundColor: _C.card,
        content: Text(msg,
            style: TextStyle(color: error ? _C.error : _C.text)),
      ));
  }

  Future<bool> _confirm({
    required String title,
    required String message,
    required String action,
    bool danger = true,
  }) async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (c) => Container(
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
            Text(title,
                style: const TextStyle(
                    fontFamily: 'Newsreader',
                    fontFamilyFallback: ['Georgia', 'serif'],
                    fontSize: 26,
                    height: 1.15,
                    color: _C.text)),
            const SizedBox(height: 8),
            Text(message, style: const TextStyle(color: _C.textSecondary)),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: () => Navigator.pop(c, true),
                style: ElevatedButton.styleFrom(
                  backgroundColor: danger ? _C.error : _C.accent,
                  foregroundColor: _C.bg,
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26)),
                ),
                child: Text(action,
                    style: const TextStyle(
                        fontWeight: FontWeight.w600, fontSize: 15)),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              height: 52,
              child: OutlinedButton(
                onPressed: () => Navigator.pop(c, false),
                style: OutlinedButton.styleFrom(
                  foregroundColor: _C.text,
                  side: const BorderSide(color: _C.divider),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(26)),
                ),
                child: const Text('Cancel', style: TextStyle(fontSize: 15)),
              ),
            ),
          ],
        ),
      ),
    );
    return ok == true;
  }

  // ---------- actions ----------

  Future<void> _editName() async {
    final u = _user;
    if (u == null) return;
    // The sheet owns its text controller (see _EditNameSheet), so it is
    // disposed only after the sheet has fully closed.
    final String? result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _C.secondaryBg,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(26))),
      builder: (_) => _EditNameSheet(initial: u.displayName ?? ''),
    );
    if (!mounted) return;
    if (result == null || result.isEmpty || result == u.displayName) return;
    try {
      // Saves to the database and updates the local object (notifies listeners).
      await _users.updateName(result);
      _toast('Name updated');
    } catch (_) {
      _toast('Could not update your name', error: true);
    }
  }

  Future<void> _verifyEmail() async {
    try {
      await _auth.resendVerification();
      _toast('Verification email sent to ${_user?.email}');
    } on AuthFailure catch (e) {
      _toast(e.message, error: true);
    } catch (_) {
      _toast('Could not send the email', error: true);
    }
  }

  /// "Change password": the forgot-password page emails a 6-digit code to this
  /// address, then asks for the code and the new password.
  void _resetPassword() {
    final mail = _user?.email;
    if (mail == null) return;
    Navigator.pushNamed(context, ProfilePage.forgotRoute, arguments: mail);
  }

  /// Removes every transcript (audio, transcript, and the cloud copy) one by one.
  Future<void> _wipeLocal() async {
    for (final j in List<QueueTranscript>.from(_queue.transcripts)) {
      await _queue.remove(j);
    }
  }

  Future<void> _clearData() async {
    final ok = await _confirm(
      title: 'Delete all transcripts?',
      message:
          'Every transcript and audio copy will be permanently deleted from this device and from your account.',
      action: 'Delete everything',
    );
    if (!ok) return;
    setState(() => _busy = true);
    await _wipeLocal();
    if (!mounted) return;
    setState(() => _busy = false);
    _toast('All transcripts deleted');
  }

  void _goLogin() {
    Navigator.pushNamedAndRemoveUntil(
        context, ProfilePage.loginRoute, (r) => false);
  }

  Future<void> _signOut() async {
    final ok = await _confirm(
      title: 'Sign out?',
      message: 'Your transcripts stay on this device.',
      action: 'Sign out',
      danger: false,
    );
    if (!ok) return;
    try {
      // Signs out of Supabase and clears the user. The queue and the
      // recordings follow by themselves (AppData watches the account).
      await _auth.logout();
    } catch (_) {
      _users.clear(); // could not reach the server: still sign out here
    }
    if (mounted) _goLogin();
  }

  Future<void> _deleteAccount() async {
    final uid = _user?.uid;
    if (uid == null) return;
    final ok = await _confirm(
      title: 'Delete your account?',
      message:
          'Your account, every transcript and every audio copy will be permanently deleted. This cannot be undone.',
      action: 'Delete account',
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      // Server first: if it fails, nothing on this device is touched. It
      // removes the auth user and, by cascade, the profile, recordings,
      // segments and usage, then signs out here.
      await _auth.deleteAccount();
      await _queue.deleteLocalFolder(uid); // audio, transcripts, transcripts.json
      if (mounted) _goLogin();
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      _toast('Could not delete the account. Check your connection and try again.',
          error: true);
    }
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    final u = _user;
    return Scaffold(
      backgroundColor: _C.bg,
      body: SafeArea(
        child: AnimatedBuilder(
          animation: _intro,
          builder: (context, _) {
            return Stack(
              children: [
                Column(
                  children: [
                    _enter(0, _topBar()),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                        physics: const BouncingScrollPhysics(),
                        children: [
                          _enter(0.05, _identity(u)),
                          const SizedBox(height: 22),
                          _enter(0.14, _stats()),
                          const SizedBox(height: 22),
                          _enter(0.22, _sectionTitle('Account')),
                          const SizedBox(height: 8),
                          _enter(0.26, _accountCard(u)),
                          const SizedBox(height: 22),
                          _enter(0.34, _sectionTitle('Your data')),
                          const SizedBox(height: 8),
                          _enter(0.38, _dataCard()),
                          if (u != null) ...[
                            const SizedBox(height: 22),
                            _enter(0.46, _dangerCard()),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
                if (_busy)
                  Positioned.fill(
                    child: Container(
                      color: _C.bg.withOpacity(0.6),
                      child: const Center(
                        child: SizedBox(
                          width: 26,
                          height: 26,
                          child: CircularProgressIndicator(
                              strokeWidth: 2.4, color: _C.accent),
                        ),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
      child: Row(
        children: [
          Semantics(
            button: true,
            label: 'Back',
            child: _Pressable(
              onTap: () => Navigator.maybePop(context),
              child: Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _C.card,
                  shape: BoxShape.circle,
                  border: Border.all(color: _C.divider),
                ),
                child: const Icon(Icons.arrow_back_ios_new,
                    size: 18, color: _C.text),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t) => Text(
        t,
        style: const TextStyle(
          fontFamily: 'Newsreader',
          fontFamilyFallback: ['Georgia', 'serif'],
          fontSize: 21,
          color: _C.text,
        ),
      );

  Widget _identity(model.User? u) {
    final scale = 0.8 + 0.2 * Curves.easeOutBack.transform(_p(0.05, 0.4));
    return Column(
      children: [
        const SizedBox(height: 4),
        Transform.scale(
          scale: scale,
          child: Container(
            width: 92,
            height: 92,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _C.accent.withOpacity(0.16),
              border: Border.all(color: _C.accent2, width: 1.5),
            ),
            child: Text(
              _initials,
              style: const TextStyle(
                fontFamily: 'Newsreader',
                fontFamilyFallback: ['Georgia', 'serif'],
                fontSize: 36,
                color: _C.accent,
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          _name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontFamily: 'Newsreader',
            fontFamilyFallback: ['Georgia', 'serif'],
            fontSize: 30,
            height: 1.1,
            letterSpacing: -0.3,
            color: _C.text,
          ),
        ),
        if (u?.email != null) ...[
          const SizedBox(height: 4),
          Text(u!.email!,
              style: const TextStyle(fontSize: 13, color: _C.muted)),
          const SizedBox(height: 8),
          Container(
            height: 24,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: (_verified ? _C.accent : _C.sand).withOpacity(0.16),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              _verified ? 'Email verified' : 'Email not verified',
              style: TextStyle(
                  fontSize: 12, color: _verified ? _C.accent : _C.sand),
            ),
          ),
        ],
        if (u == null) ...[
          const SizedBox(height: 4),
          const Text('You are not signed in.',
              style: TextStyle(fontSize: 13, color: _C.muted)),
          const SizedBox(height: 14),
          _Pressable(
            onTap: _goLogin,
            child: Container(
              height: 48,
              padding: const EdgeInsets.symmetric(horizontal: 28),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _C.text,
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Text('Sign in',
                  style: TextStyle(
                      color: _C.bg,
                      fontSize: 15,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ],
    );
  }

  Widget _stats() {
    final t = _p(0.14, 0.7);
    Widget cell(String value, String label) => Expanded(
          child: Column(
            children: [
              Text(
                value,
                style: const TextStyle(
                  fontFamily: 'Newsreader',
                  fontFamilyFallback: ['Georgia', 'serif'],
                  fontSize: 28,
                  color: _C.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(label,
                  style: const TextStyle(fontSize: 12, color: _C.muted)),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 18),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: [
            cell('${(_transcripts * t).round()}', 'Transcripts'),
            const VerticalDivider(color: _C.divider, width: 1),
            cell('${(_minutes * t).round()}', 'Minutes'),
            const VerticalDivider(color: _C.divider, width: 1),
            cell(_size((_bytes * t).round()), 'On device'),
          ],
        ),
      ),
    );
  }

  Widget _card(List<Widget> rows) {
    final children = <Widget>[];
    for (int i = 0; i < rows.length; i++) {
      children.add(rows[i]);
      if (i != rows.length - 1) {
        children.add(const Divider(color: _C.divider, height: 1));
      }
    }
    return Container(
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.divider),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(children: children),
      ),
    );
  }

  Widget _row(IconData icon, String title, String? sub, VoidCallback onTap,
      {bool danger = false, bool chevron = true}) {
    final color = danger ? _C.error : _C.text;
    return _Pressable(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: _C.secondaryBg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon,
                  size: 18, color: danger ? _C.error : _C.textSecondary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: color)),
                  if (sub != null)
                    Text(sub,
                        style:
                            const TextStyle(fontSize: 12, color: _C.muted)),
                ],
              ),
            ),
            if (chevron)
              const Icon(Icons.chevron_right,
                  size: 20, color: _C.textSecondary),
          ],
        ),
      ),
    );
  }

  Widget _accountCard(model.User? u) {
    final rows = <Widget>[];
    if (u != null) {
      rows.add(_row(Icons.person_outline, 'Edit name', _name, _editName));
      if (!_verified && u.email != null) {
        rows.add(_row(Icons.mark_email_unread_outlined, 'Verify email',
            'Send a verification link to ${u.email}', _verifyEmail));
      }
      if (_hasPassword) {
        rows.add(_row(Icons.lock_outline, 'Change password',
            'We email you a reset link', _resetPassword));
      }
      rows.add(_row(Icons.logout, 'Sign out', null, _signOut));
    } else {
      rows.add(_row(Icons.login, 'Sign in', 'Sync your account', _goLogin));
    }
    return _card(rows);
  }

  Widget _dataCard() {
    return _card([
      _row(Icons.delete_sweep_outlined, 'Delete all transcripts',
          'Removes transcripts and audio from this device', _clearData,
          danger: true, chevron: false),
    ]);
  }

  Widget _dangerCard() {
    return _card([
      _row(Icons.person_remove_outlined, 'Delete account',
          'Permanently removes your account', _deleteAccount,
          danger: true, chevron: false),
    ]);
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

/// Bottom sheet for editing the name. It is a StatefulWidget so that the
/// TextEditingController lives and dies with the sheet itself. Disposing the
/// controller from the page right after the sheet is popped breaks Flutter,
/// because the sheet is still animating out at that moment.
class _EditNameSheet extends StatefulWidget {
  final String initial;
  const _EditNameSheet({required this.initial});

  @override
  State<_EditNameSheet> createState() => _EditNameSheetState();
}

class _EditNameSheetState extends State<_EditNameSheet> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() => Navigator.pop(context, _controller.text.trim());

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 20 + MediaQuery.of(context).viewInsets.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Edit name',
              style: TextStyle(
                  fontFamily: 'Newsreader',
                  fontFamilyFallback: ['Georgia', 'serif'],
                  fontSize: 24,
                  color: _C.text)),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            height: 52,
            decoration: BoxDecoration(
              color: _C.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _C.divider),
            ),
            child: TextField(
              controller: _controller,
              autofocus: true,
              textCapitalization: TextCapitalization.words,
              cursorColor: _C.accent,
              style: const TextStyle(color: _C.text),
              onSubmitted: (_) => _save(),
              decoration: const InputDecoration(
                border: InputBorder.none,
                hintText: 'Your name',
                hintStyle: TextStyle(color: _C.muted),
              ),
            ),
          ),
          const SizedBox(height: 14),
          _Pressable(
            onTap: _save,
            child: Container(
              height: 52,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _C.text,
                borderRadius: BorderRadius.circular(26),
              ),
              child: const Text('Save',
                  style: TextStyle(
                      color: _C.bg,
                      fontSize: 15,
                      fontWeight: FontWeight.w600)),
            ),
          ),
        ],
      ),
    );
  }
}