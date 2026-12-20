import 'package:firebase_auth/firebase_auth.dart' as fb;
import 'package:flutter/foundation.dart';

import 'package:verbal/Models/recording.dart';
import 'package:verbal/Models/user.dart';
import 'package:verbal/Database/cloud_store.dart';
import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Database/user_repository.dart';

/// The app's copy of the database objects.
///
/// Pages read [user] and [recordings] from here and never query Firestore
/// themselves. The data is loaded once after login ([loadAfterLogin]) or at
/// app start with a saved session ([loadCurrent]), and kept up to date by the
/// queue when a transcript is finished, edited or deleted.
///
/// Loading is guarded: if a load for the same account is already running,
/// callers wait for that one instead of starting a second one. This matters
/// because the login page and the Wrapper can both ask for a load at the same
/// moment.
class AppData extends ChangeNotifier {
  AppData._();
  static final AppData instance = AppData._();

  User? _user;
  final List<Recording> _recordings = [];
  bool _loaded = false;

  // Load guard.
  Future<void>? _loading;
  String? _loadingUid;

  /// Bumped by [clear]. A load that started before a sign-out sees that the
  /// number changed and stops, so it cannot put old data back after logout.
  int _generation = 0;

  User? get user => _user;
  bool get loaded => _loaded;

  /// Finished transcripts, newest first.
  List<Recording> get recordings => List.unmodifiable(_recordings);

  Recording? recordingById(String id) {
    for (final r in _recordings) {
      if (r.id == id) return r;
    }
    return null;
  }

  // ---------- load / clear ----------

  /// Call right after a successful sign in or registration:
  ///   await AppData.instance.loadAfterLogin(firebaseUser, name: fullName);
  ///
  /// Creates the profile on first login, switches the local queue to this
  /// account, then reads the user and all recordings from Firestore ONCE.
  ///
  /// Safe to call more than once: a second call for the same account while a
  /// load is running just waits for the running one.
  Future<void> loadAfterLogin(fb.User firebaseUser, {String? name}) async {
    final String uid = firebaseUser.uid;

    // Same account is already loading: share that load.
    if (_loading != null && _loadingUid == uid) return _loading!;

    // Another account is still loading: let it finish first, then continue.
    if (_loading != null) {
      try {
        await _loading;
      } catch (_) {}
      // It may have finished the very account we want.
      if (_loaded && _user?.uid == uid) return;
      if (_loading != null && _loadingUid == uid) return _loading!;
    }

    _loadingUid = uid;
    final Future<void> run = _load(firebaseUser, name: name);
    _loading = run;
    try {
      await run;
    } finally {
      if (identical(_loading, run)) {
        _loading = null;
        _loadingUid = null;
      }
    }
  }

  Future<void> _load(fb.User firebaseUser, {String? name}) async {
    // A different account than the one in memory: drop the old data first.
    final String? oldUid = _user?.uid;
    if (oldUid != null && oldUid != firebaseUser.uid) clear();

    final int gen = _generation;
    bool stale() => gen != _generation; // signed out while loading

    await UserRepository.ensureProfile(firebaseUser, name: name);
    if (stale()) return;

    await JobQueue.instance.switchUser();
    if (stale()) return;

    // Show something right away from the login itself.
    _user = User(
      uid: firebaseUser.uid,
      email: firebaseUser.email,
      displayName: name ?? firebaseUser.displayName,
    );
    notifyListeners();

    final profile = await UserRepository.load();
    if (stale()) return;
    if (profile != null) _user = User.fromMap(profile);

    final remote = await CloudStore.instance.fetchJobs();
    if (stale()) return;
    if (remote != null) {
      _recordings
        ..clear()
        ..addAll(remote
            .where((m) => m['status'] == 'done' && m['deleted'] != true)
            .map(Recording.fromMap));
    }
    _loaded = true;
    notifyListeners();

    // Merge the cloud list into the local queue.
    await JobQueue.instance.syncFromCloud();
  }

  /// Call at app start when someone may already be signed in (the Wrapper
  /// does this). Does nothing when nobody is signed in or this account is
  /// already loaded. Safe to call many times.
  Future<void> loadCurrent() async {
    final fb.User? fbUser = fb.FirebaseAuth.instance.currentUser;
    if (fbUser == null) return;
    if (_loaded && _user?.uid == fbUser.uid) return;
    await loadAfterLogin(fbUser);
  }

  /// Re-reads the profile and transcripts from Firestore (pull to refresh on
  /// the Profile page). Does not touch the local queue, so a running
  /// transcription continues.
  Future<void> refresh() async {
    if (fb.FirebaseAuth.instance.currentUser == null) return;
    final int gen = _generation;

    final profile = await UserRepository.load();
    if (gen != _generation) return; // signed out meanwhile
    if (profile != null) _user = User.fromMap(profile);

    final remote = await CloudStore.instance.fetchJobs();
    if (gen != _generation) return;
    if (remote != null) {
      _recordings
        ..clear()
        ..addAll(remote
            .where((m) => m['status'] == 'done' && m['deleted'] != true)
            .map(Recording.fromMap));
    }
    _loaded = true;
    notifyListeners();
  }

  /// Call after logout (then call `JobQueue.instance.switchUser()`).
  /// Also stops any load that is still running.
  void clear() {
    _generation++;
    _loading = null;
    _loadingUid = null;
    _user = null;
    _recordings.clear();
    _loaded = false;
    notifyListeners();
  }

  // ---------- updates (called by the queue and the pages) ----------

  /// A transcript finished or was imported: add it, or replace the old copy.
  void putRecording(Recording r) {
    final i = _recordings.indexWhere((x) => x.id == r.id);
    if (i >= 0) {
      _recordings[i] = r;
    } else {
      _recordings.insert(0, r);
    }
    _recordings.sort((a, b) => (b.createdAt ?? DateTime(0))
        .compareTo(a.createdAt ?? DateTime(0)));
    notifyListeners();
  }

  /// The user edited the text in the Editor.
  void setTranscript(String id, String text) {
    final i = _recordings.indexWhere((x) => x.id == id);
    if (i < 0) return;
    _recordings[i] = _recordings[i].copyWith(transcript: text);
    notifyListeners();
  }

  void removeRecording(String id) {
    _recordings.removeWhere((x) => x.id == id);
    notifyListeners();
  }

  /// Profile page: the user changed their name.
  Future<void> updateName(String name) async {
    await UserRepository.updateName(name);
    _user = _user?.copyWith(displayName: name.trim());
    notifyListeners();
  }
}