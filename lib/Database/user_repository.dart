import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_store.dart';

/// The user's profile document: users/{uid}.
/// Firebase Auth keeps the email and password; this document keeps what the
/// app needs next to it. Never store a password here.
///
/// Call [ensureProfile] after every successful sign in or registration:
///   await UserRepository.ensureProfile(user, name: fullNameFromSignUp);
///
/// pubspec.yaml: cloud_firestore, firebase_auth, shared_preferences
class UserRepository {
  static DocumentReference<Map<String, dynamic>> _ref(String uid) =>
      FirebaseFirestore.instance.collection('users').doc(uid);

  /// Creates the profile on first login, otherwise only updates lastLoginAt.
  static Future<void> ensureProfile(User user, {String? name}) async {
    try {
      final ref = _ref(user.uid);
      final snap = await ref.get();
      if (!snap.exists) {
        final prefs = await SharedPreferences.getInstance();
        final email = user.email ?? '';
        await ref.set({
          'uid': user.uid,
          'email': email,
          'displayName': (name != null && name.trim().isNotEmpty)
              ? name.trim()
              : (user.displayName ??
                  (email.contains('@') ? email.split('@').first : 'User')),
          'createdAt': FieldValue.serverTimestamp(),
          'lastLoginAt': FieldValue.serverTimestamp(),
          // Saved by the onboarding page when the terms were accepted.
          'termsVersion': prefs.getString('terms_version'),
        });
      } else {
        await ref.update({'lastLoginAt': FieldValue.serverTimestamp()});
      }
    } catch (_) {}
  }

  static Future<Map<String, dynamic>?> load() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    try {
      return (await _ref(uid).get()).data();
    } catch (_) {
      return null;
    }
  }

  static Future<void> updateName(String name) async {
    final u = FirebaseAuth.instance.currentUser;
    if (u == null) return;
    try {
      await u.updateDisplayName(name.trim());
      await _ref(u.uid).set({'displayName': name.trim()}, SetOptions(merge: true));
    } catch (_) {}
  }

  /// Call BEFORE deleting the Firebase Auth account (rules need the login).
  static Future<void> deleteEverything() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    await CloudStore.instance.deleteAllJobs();
    try {
      await FirebaseFirestore.instance.collection('usage').doc(uid).delete();
    } catch (_) {}
    try {
      await _ref(uid).delete();
    } catch (_) {}
  }
}