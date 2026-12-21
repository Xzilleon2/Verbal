import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:verbal/Controllers/user_controller.dart';
import 'package:verbal/Models/User/user.dart';

/// An error with a message that is safe to show to the user.
class AuthFailure implements Exception {
  final String message;
  final String? code;
  const AuthFailure(this.message, {this.code});

  @override
  String toString() => message;
}

class AuthController extends ChangeNotifier {
  // ---------- constructor ----------

  /// Picks up a saved session (the user stays logged in after a restart) and
  /// listens for sign in / sign out.
  ///
  /// [client] is for tests; by default the app's Supabase client is used.
  AuthController(this.users, {sb.SupabaseClient? client})
      : _client = client ?? sb.Supabase.instance.client {
    final saved = _auth.currentUser;
    if (saved != null) unawaited(users.loadProfile(_fromAuth(saved)));
    _sub = _auth.onAuthStateChange.listen(_onAuthChange);
  }

  /// The user's data. Screens read the name, email and so on from here.
  final UserController users;

  final sb.SupabaseClient _client;
  final Logger _logger = Logger();
  late final StreamSubscription<sb.AuthState> _sub;

  bool _busy = false;
  bool _disposed = false;

  sb.GoTrueClient get _auth => _client.auth;

  @override
  void dispose() {
    _disposed = true;
    _sub.cancel();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---------- getters ----------

  /// True when Supabase holds a session (even if the profile is still loading).
  bool get isSignedIn => _auth.currentUser != null;

  /// True while a sign in / sign up / delete request is running.
  bool get busy => _busy;

  /// True when the signed-in account has a confirmed email address.
  bool get isEmailVerified => _auth.currentUser?.emailConfirmedAt != null;

  /// True when the account signs in with a password (an email identity), so
  /// "Change password" makes sense.
  bool get hasPassword =>
      _auth.currentUser?.identities?.any((i) => i.provider == 'email') ?? false;

  /// The auth user id, straight from the session.
  String? get userId => _auth.currentUser?.id;

  /// The signed-in user (kept by [users]).
  User? get currentUser => users.user;
  Stream<User?> get userChanges => users.userChanges;
  Stream<User?> get authStateChanges => users.userChanges;

  // ---------- setters ----------

  set _isBusy(bool value) {
    if (_busy == value) return;
    _busy = value;
    notifyListeners();
  }

  // ---------- sign in ----------

  Future<User?> signIn(String email, String password) {
    return _guard('Sign in', () async {
      final res = await _auth.signInWithPassword(
        email: _clean(email),
        password: password,
      );
      final authUser = res.user;
      if (authUser == null) {
        throw const AuthFailure('Sign in failed. Please try again.');
      }

      // Hand the login data to the user controller; it loads the profile.
      await users.loadProfile(_fromAuth(authUser));
      _logger.i('Signed in.');
      return users.user;
    });
  }

  // ---------- sign up ----------

  /// Creates the account and returns the new [User].
  /// Throws [AuthFailure] (code `user_already_exists`) when the email is taken.
  Future<User?> signUp(
    String email,
    String password, {
    String? displayName,
  }) {
    final String cleanEmail = _clean(email);
    final String name = (displayName ?? '').trim();
    final String finalName = name.isNotEmpty ? name : _nameFromEmail(cleanEmail);

    return _guard('Sign up', () async {
      final res = await _auth.signUp(
        email: cleanEmail,
        password: password,
        data: {'display_name': finalName},
      );
      final sb.User? created = res.user;
      if (created == null) {
        throw const AuthFailure('Could not create the account. Try again.');
      }

      // "Confirm email" ON: Supabase hides whether an email is taken and
      // answers success with an empty identities list.
      if (created.identities != null && created.identities!.isEmpty) {
        throw const AuthFailure(
          'This email already has an account. Try signing in instead.',
          code: 'user_already_exists',
        );
      }

      // "Confirm email" ON: the account exists but there is no session yet.
      if (res.session == null) {
        throw const AuthFailure(
          'Account created. Check your email to confirm it, then sign in.',
          code: 'email_confirmation_required',
        );
      }

      // Hand the new account to the user controller; it saves the profile.
      final now = DateTime.now();
      final profile = await users.createProfile(User(
        uid: created.id,
        email: cleanEmail,
        displayName: finalName,
        createdAt: now,
        lastLoginAt: now,
      ));
      _logger.i('Signed up.');
      return profile;
    });
  }

  // ---------- logout ----------

  Future<void> logout() async {
    try {
      await _auth.signOut();
      users.clear();
      _logger.i('Logged out.');
    } catch (e, st) {
      _logger.e('Logout failed.', error: e, stackTrace: st);
      rethrow;
    }
  }

  // ---------- other account actions ----------

  /// Asks for the password again (before deleting the account).
  Future<bool> verifyPassword(String password) async {
    final mail = _auth.currentUser?.email;
    if (mail == null) return false;
    try {
      await _auth.signInWithPassword(email: mail, password: password);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Deletes the account and all its data, then clears the local session.
  Future<void> deleteAccount() async {
    _isBusy = true;
    try {
      await users.deleteData();
      await _auth.signOut(scope: sb.SignOutScope.local);
      users.clear();
      _logger.i('Account deleted.');
    } catch (e, st) {
      _logger.e('Delete account failed.', error: e, stackTrace: st);
      rethrow;
    } finally {
      _isBusy = false;
    }
  }

  // ---------- email verification ----------

  /// Sends the confirmation email again to the signed-in user.
  Future<void> resendVerification() async {
    final mail = _auth.currentUser?.email;
    if (mail == null) throw const AuthFailure('You are not signed in.');
    await _guard('Resend verification', () async {
      await _auth.resend(type: sb.OtpType.signup, email: mail);
      _logger.i('Verification email sent again.');
    });
  }

  // ---------- password reset ----------

  Future<void> sendPasswordReset(String email) {
    return _guard('Password reset', () async {
      await _auth.resetPasswordForEmail(_clean(email), redirectTo: 'verbal://reset-password',);
      _logger.i('Password reset code requested.');
    });
  }

  Future<User?> resetPasswordWithCode(
    String email,
    String code,
    String newPassword,
  ) {
    return _guard('Password reset', () async {
      final res = await _auth.verifyOTP(
        type: sb.OtpType.recovery,
        email: _clean(email),
        token: code.trim(),
      );
      final sb.User? authUser = res.user ?? _auth.currentUser;
      if (authUser == null) {
        throw const AuthFailure('That code is wrong or has expired.');
      }

      try {
        await _auth.updateUser(sb.UserAttributes(password: newPassword));
      } catch (e) {
        await _auth.signOut(scope: sb.SignOutScope.local);
        users.clear();
        if (e is sb.AuthException) {
          throw AuthFailure(
            '${_failure(e).message} Request a new code and try again.',
            code: e.code,
          );
        }
        rethrow;
      }

      // Hand the signed-in user to the user controller.
      await users.loadProfile(_fromAuth(authUser));
      _logger.i('Password reset done.');
      return users.user;
    });
  }

  // ---------- older names, so current screens keep compiling ----------

  Future<User?> signInWithEmailAndPassword(String email, String password) =>
      signIn(email, password);

  Future<User?> registerWithEmailAndPassword(
    String email,
    String password, {
    String? displayName,
  }) =>
      signUp(email, password, displayName: displayName);

  Future<void> signOut() => logout();

  // ---------- internals ----------

  /// Supabase told us the session changed (sign in, sign out, saved session).
  void _onAuthChange(sb.AuthState s) {
    final au = s.session?.user;
    if (au == null) {
      users.clear();
      return;
    }
    if (s.event == sb.AuthChangeEvent.signedIn ||
        s.event == sb.AuthChangeEvent.initialSession) {
      unawaited(users.loadProfile(_fromAuth(au)));
    }
  }

  /// Runs an auth request with the busy flag, logging and friendly errors.
  Future<T> _guard<T>(String action, Future<T> Function() body) async {
    _isBusy = true;
    try {
      _logger.i('$action started.');
      return await body();
    } on AuthFailure {
      rethrow;
    } on sb.AuthException catch (e, st) {
      _logger.e('$action failed: ${e.code ?? e.message}',
          error: e, stackTrace: st);
      throw _failure(e);
    } on SocketException {
      throw const AuthFailure('Network error. Check your connection.',
          code: 'network');
    } catch (e, st) {
      _logger.f('Unexpected ${action.toLowerCase()} error.',
          error: e, stackTrace: st);
      rethrow;
    } finally {
      _isBusy = false;
    }
  }

  /// Supabase auth user -> the part of [User] that Auth knows.
  User _fromAuth(sb.User u) => User(
        uid: u.id,
        email: u.email,
        displayName: u.userMetadata?['display_name'] as String?,
        createdAt: DateTime.tryParse(u.createdAt)?.toLocal(),
        lastLoginAt: u.lastSignInAt == null
            ? null
            : DateTime.tryParse(u.lastSignInAt!)?.toLocal(),
      );

  /// Turns a Supabase error into a friendly message.
  AuthFailure _failure(sb.AuthException e) {
    final String code = (e.code ?? '').toLowerCase();
    final String msg = e.message.toLowerCase();

    String text;
    if (code == 'invalid_credentials' || msg.contains('invalid login')) {
      text = 'Incorrect email or password.';
    } else if (code == 'user_already_exists' ||
        msg.contains('already registered')) {
      text = 'This email already has an account. Try signing in instead.';
    } else if (code == 'same_password' ||
        msg.contains('different from the old password')) {
      text = 'Choose a password you have not used before.';
    } else if (code == 'otp_expired' || msg.contains('expired or is invalid')) {
      text = 'That code is wrong or has expired. Request a new one.';
    } else if (code == 'weak_password' || msg.contains('password should')) {
      text = 'Please choose a stronger password.';
    } else if (code == 'email_not_confirmed') {
      text = 'Please confirm your email first, then sign in.';
    } else if (code == 'email_address_invalid' || code == 'validation_failed') {
      text = 'That email address looks invalid.';
    } else if (code == 'user_banned') {
      text = 'This account has been disabled.';
    } else if (code.startsWith('over_') || e.statusCode == '429') {
      text = 'Too many attempts. Please try again later.';
    } else if (e is sb.AuthRetryableFetchException) {
      text = 'Network error. Check your connection.';
    } else {
      text = 'Authentication failed. Please try again.';
    }
    return AuthFailure(text, code: e.code);
  }

  static String _clean(String email) => email.trim().toLowerCase();

  static String _nameFromEmail(String email) =>
      email.contains('@') ? email.split('@').first : 'User';
}