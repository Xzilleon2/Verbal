import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verbal/Models/User/user.dart';

/// Holds the signed-in user and keeps it in sync with the `profiles` table.
///
/// It extends [User] so it may call the model's `@protected` queries. Its data
/// getters (`uid`, `email`, `name`, `initials`, ...) read from the current
/// user, so screens can read the controller like a [User]. Screens never run
/// SQL themselves.
///
/// Login, logout and passwords belong to the AuthController, which calls
/// [loadProfile], [createProfile], [clear] and [deleteData] here.
class UserController extends User with ChangeNotifier {
  // ---------- constructor ----------

  /// [initial] is an optional user to start with (for example from a saved
  /// session or a test).
  UserController({User? initial})
      : _user = initial,
        super();

  final Logger _logger = Logger();
  final StreamController<User?> _changes = StreamController<User?>.broadcast();

  User? _user;
  bool _loadingProfile = false;
  bool _disposed = false;

  // Lets two loads of the same user share one request, and lets clear()
  // cancel a load that is still running.
  int _loadToken = 0;
  Future<void>? _loading;
  String? _loadingUid;

  @override
  void dispose() {
    _disposed = true;
    _changes.close();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---------- getters ----------

  /// The current user, or null when nobody is signed in.
  User? get user => _user;
  bool get hasUser => _user != null;

  /// True while the profile row is being loaded.
  bool get loadingProfile => _loadingProfile;

  /// Emits whenever the user changes (for StreamProvider).
  Stream<User?> get userChanges => _changes.stream;

  // [User]'s data, read from the current user.
  @override
  String? get uid => _user?.uid;
  @override
  String? get email => _user?.email;
  @override
  String? get displayName => _user?.displayName;
  @override
  DateTime? get createdAt => _user?.createdAt;
  @override
  DateTime? get lastLoginAt => _user?.lastLoginAt;
  @override
  String? get termsVersion => _user?.termsVersion;
  @override
  String get name => _user?.name ?? 'Guest';
  @override
  String get initials => _user?.initials ?? '?';

  // ---------- setters (change the local object only) ----------

  /// Replaces the whole user object.
  set user(User? value) {
    _user = value;
    if (!_changes.isClosed) _changes.add(value);
    notifyListeners();
  }

  /// Changes the name shown in the app. To save it, call [updateName].
  set displayName(String? value) {
    final current = _user;
    if (current == null) return;
    user = current.copyWith(displayName: value);
  }

  set termsVersion(String? value) {
    final current = _user;
    if (current == null) return;
    user = current.copyWith(termsVersion: value);
  }

  set _isLoadingProfile(bool value) {
    if (_loadingProfile == value) return;
    _loadingProfile = value;
    notifyListeners();
  }

  // ---------- functions used by the AuthController ----------

  /// Shows [fromAuth] at once, then loads the profile row and replaces it.
  Future<void> loadProfile(User fromAuth) {
    final id = fromAuth.uid;
    if (id == null) return Future.value();
    if (_loading != null && _loadingUid == id) return _loading!;

    final token = ++_loadToken;
    user = fromAuth;
    _loadingUid = id;
    final run = _fetch(fromAuth, token).whenComplete(() {
      if (token == _loadToken) {
        _loading = null;
        _loadingUid = null;
      }
    });
    _loading = run;
    return run;
  }

  Future<void> _fetch(User fromAuth, int token) async {
    final id = fromAuth.uid!;
    _isLoadingProfile = true;
    try {
      User? profile = await selectProfile(id);

      if (profile == null) {
        // No row yet (the trigger may be late): create it. Upsert, so a row
        // created in the meantime is not an error.
        await upsertProfile(User(
          uid: id,
          email: fromAuth.email ?? '',
          displayName: fromAuth.displayName ?? fromAuth.name,
          termsVersion: await _termsVersionFromPrefs(),
        ));
        profile = await selectProfile(id);
      } else {
        // Row without a terms version: add the one saved at onboarding.
        if ((profile.termsVersion ?? '').isEmpty) {
          final saved = await _termsVersionFromPrefs();
          if (saved != null) {
            profile = profile.copyWith(termsVersion: saved);
            await upsertProfile(profile);
          }
        }
        await updateLastLogin(id);
      }

      // Only apply it if this is still the current load for this user.
      if (profile != null && token == _loadToken && uid == id) {
        user = profile;
      }
    } catch (e, st) {
      _logger.w('Could not load the profile. Using the login data for now.',
          error: e, stackTrace: st);
    } finally {
      _isLoadingProfile = false;
    }
  }

  /// Saves a new profile and makes it the current user. A failure does NOT
  /// undo the account: the profile is completed at the next login.
  Future<User> createProfile(User profile) async {
    final withTerms = profile.termsVersion != null
        ? profile
        : profile.copyWith(termsVersion: await _termsVersionFromPrefs());
    try {
      await upsertProfile(withTerms);
    } catch (e, st) {
      _logger.w('Could not save the profile yet.', error: e, stackTrace: st);
    }
    user = withTerms;
    return withTerms;
  }

  /// Logout: forget the user.
  void clear() {
    _loadToken++; // cancels a load that is still running
    _loading = null;
    _loadingUid = null;
    _loadingProfile = false;
    user = null;
  }

  /// Deletes the account's data and the auth user (see [deleteAccountAndData]).
  /// The AuthController then clears the local session.
  Future<void> deleteData() => deleteAccountAndData();

  /// Re-reads the profile from the database (pull to refresh).
  Future<void> refresh() {
    final current = _user;
    if (current == null) return Future.value();
    return loadProfile(current);
  }

  // ---------- functions for the screens ----------

  /// Saves a new name in `profiles`, then updates [user].
  Future<void> updateName(String newName) async {
    final n = newName.trim();
    final id = uid;
    if (n.isEmpty || id == null) return;
    await updateDisplayName(id, n);
    displayName = n;
  }

  // ---------- helpers ----------

  /// Saved by the onboarding page when the terms were accepted.
  static Future<String?> _termsVersionFromPrefs() async {
    try {
      return (await SharedPreferences.getInstance()).getString('terms_version');
    } catch (_) {
      return null;
    }
  }
}