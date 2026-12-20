import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase;
import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:verbal/Models/user.dart';

/// Sign in / register with email and password.
///
/// Register flow:
///   1. Create the account in Firebase Auth. Firebase refuses the request with
///      `email-already-in-use` when the email already has an account, so a
///      duplicate is stopped BEFORE anything is saved.
///   2. Save the display name on the Auth profile.
///   3. Save the profile (uid, email, name, dates, terms version) in Firestore
///      at `users/{uid}`. The password is NEVER stored by the app; Firebase Auth
///      keeps only a hash of it.
///   4. Build the local [User] object from the same data and return it.
///
/// pubspec.yaml: firebase_auth, cloud_firestore, shared_preferences, logger
class AuthService {
  final firebase.FirebaseAuth _auth = firebase.FirebaseAuth.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final Logger _logger = Logger();

  DocumentReference<Map<String, dynamic>> _profileRef(String uid) =>
      _db.collection('users').doc(uid);

  // ---------- mapping ----------

  /// Firebase user -> local [User] (uid, email, name, dates from Auth).
  User? _userFromFirebaseUser(firebase.User? user) {
    if (user == null) return null;
    return User(
      uid: user.uid,
      email: user.email,
      displayName: user.displayName,
      createdAt: user.metadata.creationTime,
      lastLoginAt: user.metadata.lastSignInTime,
    );
  }

  Stream<User?> get userChanges =>
      _auth.userChanges().map(_userFromFirebaseUser);

  Stream<User?> get authStateChanges =>
      _auth.authStateChanges().map(_userFromFirebaseUser);

  User? get currentUser => _userFromFirebaseUser(_auth.currentUser);

  // ---------- sign in ----------

  Future<User?> signInWithEmailAndPassword(
    String email,
    String password,
  ) async {
    try {
      _logger.i('Authentication attempt started.');

      final credential = await _auth.signInWithEmailAndPassword(
        email: _clean(email),
        password: password,
      );

      _logger.i('User authenticated successfully.');
      return _userFromFirebaseUser(credential.user);
    } on firebase.FirebaseAuthException catch (e, st) {
      _logger.e('Firebase authentication failed: ${e.code}',
          error: e, stackTrace: st);
      rethrow;
    } catch (e, st) {
      _logger.f('Unexpected authentication error.', error: e, stackTrace: st);
      rethrow;
    }
  }

  // ---------- register ----------

  /// Creates the account, saves it to Firestore and returns the local [User].
  ///
  /// Throws [firebase.FirebaseAuthException] with code `email-already-in-use`
  /// when the email already has an account. The login page turns that into
  /// "This email already has an account".
  Future<User?> registerWithEmailAndPassword(
    String email,
    String password, {
    String? displayName,
  }) async {
    final String cleanEmail = _clean(email);
    final String name = (displayName ?? '').trim();

    try {
      _logger.i('Registration attempt started.');

      // 1. Create the account. Duplicate emails are rejected here, nothing
      //    has been written anywhere yet.
      final credential = await _auth.createUserWithEmailAndPassword(
        email: cleanEmail,
        password: password,
      );
      final firebase.User? fbUser = credential.user;
      if (fbUser == null) {
        throw firebase.FirebaseAuthException(
          code: 'unknown',
          message: 'Account was created but no user was returned.',
        );
      }

      // 2. Name on the Auth profile.
      if (name.isNotEmpty) {
        await fbUser.updateDisplayName(name);
        await fbUser.reload();
      }

      // 3. Profile in Firestore: users/{uid}.
      final String finalName = name.isNotEmpty ? name : _nameFromEmail(cleanEmail);
      await _saveProfile(fbUser.uid, email: cleanEmail, displayName: finalName);

      _logger.i('User registered successfully.');

      // 4. Local object, built from what was just saved.
      final DateTime now = DateTime.now();
      return User(
        uid: fbUser.uid,
        email: cleanEmail,
        displayName: finalName,
        createdAt: now,
        lastLoginAt: now,
        termsVersion: await _termsVersion(),
      );
    } on firebase.FirebaseAuthException catch (e, st) {
      _logger.e('Firebase registration failed: ${e.code}',
          error: e, stackTrace: st);
      rethrow; // includes email-already-in-use
    } catch (e, st) {
      _logger.f('Unexpected registration error.', error: e, stackTrace: st);
      rethrow;
    }
  }

  /// Writes `users/{uid}`. A failure here does NOT undo the account: the
  /// profile is created again at the next step (AppData.loadAfterLogin calls
  /// UserRepository.ensureProfile, which creates it when it is missing).
  Future<void> _saveProfile(
    String uid, {
    required String email,
    required String displayName,
  }) async {
    try {
      await _profileRef(uid).set({
        'uid': uid,
        'email': email,
        'displayName': displayName,
        'createdAt': FieldValue.serverTimestamp(),
        'lastLoginAt': FieldValue.serverTimestamp(),
        'termsVersion': await _termsVersion(),
        // No password here. Firebase Auth already stores it as a hash.
      });
    } catch (e, st) {
      _logger.w('Could not save the profile yet. It will be created at login.',
          error: e, stackTrace: st);
    }
  }

  // ---------- sign out ----------

  Future<void> signOut() async {
    try {
      await _auth.signOut();
      _logger.i('User signed out successfully.');
    } catch (e, st) {
      _logger.e('Sign out failed.', error: e, stackTrace: st);
      rethrow;
    }
  }

  // ---------- helpers ----------

  static String _clean(String email) => email.trim().toLowerCase();

  static String _nameFromEmail(String email) =>
      email.contains('@') ? email.split('@').first : 'User';

  /// Saved by the onboarding page when the terms were accepted.
  static Future<String?> _termsVersion() async {
    try {
      return (await SharedPreferences.getInstance()).getString('terms_version');
    } catch (_) {
      return null;
    }
  }
}