import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:verbal/Controllers/recording_controller.dart';
import 'package:verbal/Controllers/user_controller.dart';
import 'package:verbal/Models/Recording/recording.dart';
import 'package:verbal/Models/User/user.dart';
import 'package:verbal/Services/transcription_queue.dart';

/// The app's copy of the database objects, kept so existing pages and the
/// transcription queue keep working.
///
/// It no longer holds data of its own. It is a thin bridge to the two
/// controllers that do:
///   - [UserController]       the signed-in user (profiles table)
///   - [RecordingController]  the user's recordings (recordings table)
///
/// Pages read [user] and [recordings] from here (or, better, from the
/// controllers with Provider) and never query the database themselves.
///
/// Call [attach] once in main(), after the controllers exist. From then on it
/// follows the signed-in account by itself:
///   - someone signs in (or a saved session is found): it switches the local
///     queue to that account, loads the recordings and merges the cloud list
///     into the queue,
///   - someone signs out: it switches the queue to the empty account.
/// So nothing has to be called after login or logout any more.
class AppData extends ChangeNotifier {
  AppData._();
  static final AppData instance = AppData._();

  UserController? _users;
  RecordingController? _recordings;

  // The account the queue and the recordings were last loaded for.
  String? _syncedUid;
  Future<void>? _loading;

  /// Bumped when the account changes. A load that started for the old account
  /// sees that the number changed and stops, so it cannot put old data back.
  int _generation = 0;

  /// Connects the bridge to the controllers and starts following the account.
  void attach({
    required UserController users,
    required RecordingController recordings,
  }) {
    _detach();
    _users = users;
    _recordings = recordings;
    TranscriptQueue.instance.attach(recordings); // the queue's cloud side
    users.addListener(_onUserChange);
    recordings.addListener(_forward);
    _onUserChange(); // a saved session may already be there
  }

  void _detach() {
    _users?.removeListener(_onUserChange);
    _recordings?.removeListener(_forward);
  }

  void _forward() => notifyListeners();

  void _onUserChange() {
    _checkAccount();
    notifyListeners();
  }

  /// Starts the loading when the account changed.
  void _checkAccount() {
    final String? uid = _users?.uid;
    if (uid == _syncedUid) return;

    final int gen = ++_generation;
    _syncedUid = uid;

    if (uid == null) {
      _loading = null;
      unawaited(TranscriptQueue.instance.switchUser()); // back to the empty queue
      return;
    }
    _loading = _loadFor(uid, gen).whenComplete(() {
      if (gen == _generation) _loading = null;
    });
  }

  Future<void> _loadFor(String uid, int gen) async {
    try {
      // The local queue works from this account's own folder.
      await TranscriptQueue.instance.switchUser();
      if (gen != _generation) return;

      await _recordings?.load(uid); // shares the load the controller started
      if (gen != _generation) return;

      // Merge the cloud list into the local queue.
      await TranscriptQueue.instance.syncFromCloud();
    } catch (_) {
      // Best effort. The app still works from local data.
    }
  }

  // ---------- read ----------

  User? get user => _users?.user;

  /// True once the recordings of the signed-in user have been loaded.
  bool get loaded => _recordings?.loaded ?? false;

  /// Finished transcripts, newest first.
  List<Recording> get recordings => List.unmodifiable(
      (_recordings?.items ?? const <Recording>[]).where((r) => r.isDone));

  Recording? recordingById(String id) => _recordings?.byId(id);

  // ---------- load / refresh / clear ----------

  /// Call at app start when someone may already be signed in (the Wrapper
  /// does this). Waits for the load of the current account. Does nothing when
  /// nobody is signed in. Safe to call many times.
  Future<void> loadCurrent() async {
    if (_users?.uid == null) return;
    _checkAccount();
    final Future<void>? running = _loading;
    if (running != null) await running;
  }

  /// Re-reads the profile and transcripts from the database (pull to refresh
  /// on the Profile page). Does not touch the local queue, so a running
  /// transcription continues.
  Future<void> refresh() async {
    final UserController? users = _users;
    if (users == null || users.uid == null) return;
    await Future.wait<void>([
      users.refresh(),
      _recordings?.refresh() ?? Future<void>.value(),
    ]);
  }

  /// Forgets the recordings on this device. Not needed after logout any more
  /// (the controllers clear themselves), kept for pages that still call it.
  void clear() {
    _recordings?.clear();
  }

  // ---------- updates (called by the queue and the pages) ----------

  /// A transcript finished or was imported: add it, or replace the old copy.
  /// Local only: the queue has already saved it to the database.
  void putRecording(Recording r) => _recordings?.putLocal(r);

  /// The user edited the text in the Editor.
  void setTranscript(String id, String text) =>
      _recordings?.setTextLocal(id, text);

  void removeRecording(String id) => _recordings?.removeLocal(id);

  /// Profile page: the user changed their name.
  Future<void> updateName(String name) async {
    final UserController? users = _users;
    if (users == null) return;
    await users.updateName(name);
  }
}