import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';
import 'package:verbal/Controllers/user_controller.dart';
import 'package:verbal/Models/Recording/recording.dart';
import 'package:verbal/Services/transcription_service.dart';

/// Holds the signed-in user's recordings and keeps them in sync with the
/// `recordings` table.
///
/// It extends [Recording] so it may call the model's `@protected` queries. The
/// data getters (`id`, `title`, `transcript`, `wordCount`, ...) read from the
/// [current] recording, the one open in the transcript / editor / export
/// pages, so those screens can read the controller like a [Recording]. The
/// whole list is in [items]. Screens never run SQL themselves.
///
/// Call [bindToUser] once (see main.dart): the list then loads when someone
/// signs in and is emptied when they sign out.
class RecordingController extends Recording with ChangeNotifier {
  // ---------- constructor ----------

  /// [initial] is an optional list to start with (for example in a test).
  RecordingController({List<Recording>? initial})
      : _items = List<Recording>.of(initial ?? const <Recording>[]),
        super();

  final Logger _logger = Logger();
  final StreamController<List<Recording>> _changes =
      StreamController<List<Recording>>.broadcast();

  List<Recording> _items;
  String? _currentId;
  String? _userId;
  bool _loading = false;
  bool _loaded = false;
  String? _loadError;
  bool _disposed = false;

  // Lets two loads for the same user share one request, and lets clear()
  // cancel a load that is still running.
  int _loadToken = 0;
  Future<void>? _loadingFuture;
  String? _loadingUserId;

  UserController? _boundUsers;
  VoidCallback? _userListener;

  @override
  void dispose() {
    _disposed = true;
    _unbind();
    _changes.close();
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---------- getters ----------

  /// All recordings, newest first. The list cannot be changed from outside.
  List<Recording> get items => List<Recording>.unmodifiable(_items);

  int get count => _items.length;
  bool get isEmpty => _items.isEmpty;
  bool get hasItems => _items.isNotEmpty;

  /// True while the list is being loaded.
  bool get loading => _loading;

  /// True once the list of the signed-in user has been loaded.
  bool get loaded => _loaded;

  /// A message for the user when the last load failed, else null.
  /// (Not [error]: that one is the current recording's own error text.)
  String? get loadError => _loadError;

  /// Emits the list whenever it changes (for StreamProvider).
  Stream<List<Recording>> get itemsChanges => _changes.stream;

  /// The recording open in the detail pages, or null. Always the latest copy
  /// from [items].
  Recording? get current {
    final id = _currentId;
    if (id == null) return null;
    for (final r in _items) {
      if (r.id == id) return r;
    }
    return null;
  }

  bool get hasCurrent => current != null;

  /// The recording with this id, or null.
  Recording? byId(String id) {
    for (final r in _items) {
      if (r.id == id) return r;
    }
    return null;
  }

  // [Recording]'s data, read from the current recording.
  @override
  String? get id => current?.id;
  @override
  String? get userId => current?.userId;
  @override
  String? get title => current?.title;
  @override
  String? get transcript => current?.transcript;
  @override
  String? get status => current?.status;
  @override
  DateTime? get createdAt => current?.createdAt;
  @override
  DateTime? get finishedAt => current?.finishedAt;
  @override
  double? get durationSec => current?.durationSec;
  @override
  String? get language => current?.language;
  @override
  int? get sizeBytes => current?.sizeBytes;
  @override
  String? get error => current?.error;

  // ---------- setters (change the local objects only) ----------

  /// Replaces the whole list.
  set items(List<Recording> value) {
    _items = List<Recording>.of(value);
    _emit();
  }

  /// Opens a recording in the detail pages (null closes it).
  set current(Recording? value) {
    _currentId = value?.id;
    _emit();
  }

  /// Changes the title shown in the app. To save it, call [rename].
  set title(String? value) {
    final id = _currentId;
    if (id == null) return;
    _replace(id, (r) => r.copyWith(title: value));
  }

  /// Changes the text shown in the app. To save it, call [updateText].
  set transcript(String? value) {
    final id = _currentId;
    if (id == null) return;
    _replace(id, (r) => r.copyWith(transcript: value));
  }

  set _isLoading(bool value) {
    if (_loading == value) return;
    _loading = value;
    notifyListeners();
  }

  // ---------- following the signed-in user ----------

  /// Follows the [UserController]: loads the list when a user signs in, empties
  /// it when the user signs out or changes. Call once, after both controllers
  /// are created.
  void bindToUser(UserController users) {
    _unbind();
    _boundUsers = users;
    _userListener = () => _syncUser(users.uid);
    users.addListener(_userListener!);
    _syncUser(users.uid);
  }

  void _unbind() {
    final listener = _userListener;
    if (listener != null) _boundUsers?.removeListener(listener);
    _userListener = null;
    _boundUsers = null;
  }

  void _syncUser(String? uid) {
    if (uid == _userId) return; // same user: nothing to do
    clear();
    _userId = uid;
    if (uid != null) unawaited(load(uid));
  }

  // ---------- functions for the screens ----------

  /// Loads the list of [userId]. Failures are kept in [loadError]; the list
  /// that was already there stays.
  Future<void> load(String userId) {
    _userId = userId;
    if (_loadingFuture != null && _loadingUserId == userId) {
      return _loadingFuture!;
    }

    final token = ++_loadToken;
    _loadingUserId = userId;
    final run = _load(userId, token).whenComplete(() {
      if (token == _loadToken) {
        _loadingFuture = null;
        _loadingUserId = null;
      }
    });
    _loadingFuture = run;
    return run;
  }

  Future<void> _load(String userId, int token) async {
    _loadError = null;
    _isLoading = true;
    try {
      final rows = await selectRecordings(userId);
      // clear() or another load ran in the meantime: do not overwrite it.
      if (token != _loadToken) return;
      items = rows;
      _loaded = true;
    } catch (e, st) {
      _logger.w('Could not load the recordings.', error: e, stackTrace: st);
      if (token == _loadToken) {
        _loadError = 'Could not load your recordings. Please try again.';
      }
    } finally {
      if (token == _loadToken) _isLoading = false;
    }
  }

  /// Reloads the list for the current user (pull to refresh).
  Future<void> refresh() {
    final uid = _userId;
    return uid == null ? Future.value() : load(uid);
  }

  /// Saves a new recording and puts it at the top of [items].
  /// Throws when nobody is signed in or the save fails, so the caller can tell
  /// the user.
  Future<Recording> add(Recording draft) async {
    final uid = _userId;
    if (uid == null) throw StateError('Not signed in.');
    final saved = await insertRecording(draft.copyWith(userId: uid));
    _items = [saved, ..._items];
    _emit();
    return saved;
  }

  /// Saves a new title, then updates the list.
  Future<void> rename(String id, String newTitle) async {
    final t = newTitle.trim();
    if (t.isEmpty) return;
    await updateTitle(id, t);
    _replace(id, (r) => r.copyWith(title: t));
  }

  /// Saves the edited text, then updates the list.
  Future<void> updateText(String id, String text) async {
    await updateTranscript(id, text);
    _replace(id, (r) => r.copyWith(transcript: text));
  }

  /// Deletes the recording, then removes it from the list.
  Future<void> remove(String id) async {
    final uid = _userId;
    if (uid == null) throw StateError('Not signed in.');
    await markDeleted(uid, id);
    _items = _items.where((r) => r.id != id).toList();
    if (_currentId == id) _currentId = null;
    _emit();
  }

  /// Reloads one recording, for example to see if a queued row is done. A
  /// recording that no longer exists is removed from the list.
  Future<void> refreshOne(String id) async {
    final fresh = await selectRecording(id);
    if (fresh == null) {
      _items = _items.where((r) => r.id != id).toList();
      if (_currentId == id) _currentId = null;
      _emit();
      return;
    }
    _replace(id, (_) => fresh);
  }

  // ---- cloud sync, for the transcription queue ----
  // The queue keeps the audio and its own row list on the phone and mirrors
  // finished transcripts here. Every method is best effort: if the phone is offline
  // or Supabase fails, nothing throws and the queue keeps working from its
  // local copy. (Supabase keeps no offline write queue: a write made offline
  // is lost, and the queue's next sync uploads what is missing.)
  // The maps use the column names of `recordings` (snake_case): id, title,
  // size_bytes, created_at, status, error, finished_at, duration_sec,
  // language, text, deleted, deleted_at.

  /// Creates or updates one queue entry (no transcript text).
  ///
  /// Returns false when the row was deleted on another device: nothing is
  /// written, so a device with an old copy cannot bring a deleted row back.
  /// Returns true in every other case, also when offline.
  Future<bool> upsertTranscript(Map<String, dynamic> data) async {
    final uid = _userId;
    if (uid == null) return true;
    try {
      if (await isMarkedDeleted('${data['id']}')) return false;
      await upsertTranscriptRow(uid, data);
      return true;
    } catch (_) {
      return true;
    }
  }

  /// Newest first, deleted markers included. Null when the list could not be
  /// read.
  Future<List<Map<String, dynamic>>?> fetchTranscripts() async {
    final uid = _userId;
    if (uid == null) return null;
    try {
      return await selectTranscriptRows(uid);
    } catch (_) {
      return null;
    }
  }

  /// Live list of the user's transcripts (including deleted markers). Empty stream
  /// when nobody is signed in.
  Stream<List<Map<String, dynamic>>> watchTranscripts() {
    final uid = _userId;
    if (uid == null) return const Stream.empty();
    return streamTranscriptRows(uid);
  }

  /// Saves the whole transcript: text on the row, segments in their own table.
  /// Used again after the user edits the text.
  Future<void> saveTranscript(String transcriptId, Transcript t) async {
    final uid = _userId;
    if (uid == null) return;
    try {
      // Deleted on another device while this one was transcribing: save nothing.
      if (await isMarkedDeleted(transcriptId)) return;
      await upsertTranscriptText(
        uid,
        transcriptId,
        text: t.text,
        language: t.language,
        durationSec: t.duration,
        segments: t.toJson()['segments'] as List,
      );
    } catch (_) {}
  }

  /// Rebuilds a transcript from the cloud. Null if it is not there.
  Future<Transcript?> loadTranscript(String transcriptId) async {
    if (_userId == null) return null;
    try {
      final row = await selectTranscriptText(transcriptId);
      if (row == null || row['deleted'] == true || row['text'] == null) {
        return null;
      }
      return Transcript.fromJson({
        'text': row['text'],
        'language': row['language'] ?? '',
        'duration': row['duration_sec'] ?? 0,
        'segments': await selectSegments(transcriptId),
      });
    } catch (_) {
      return null;
    }
  }

  /// Marks the row as deleted in the cloud (text and segments erased). Other
  /// devices see the marker and remove their copies. Best effort; the list on
  /// screen is updated by [removeLocal].
  Future<void> deleteTranscript(String transcriptId) async {
    final uid = _userId;
    if (uid == null) return;
    try {
      await markDeleted(uid, transcriptId);
    } catch (_) {}
  }

  /// Deletes deleted-markers older than [olderThan] for good.
  Future<void> purgeOldDeleted({
    Duration olderThan = const Duration(days: 30),
  }) async {
    final uid = _userId;
    if (uid == null) return;
    try {
      await deleteMarkersBefore(uid, DateTime.now().subtract(olderThan));
    } catch (_) {}
  }

  /// For "Delete account": removes every row completely, markers included.
  Future<void> deleteAllTranscripts() async {
    final uid = _userId;
    if (uid == null) return;
    try {
      await deleteAllRows(uid);
    } catch (_) {}
  }

  // ---- local-only updates, for the transcription queue ----
  // The queue saves to the database itself; these only keep the list on the
  // screen in step, without a second database call.

  /// A recording finished or was imported on this device: add it, or replace
  /// the old copy.
  void putLocal(Recording r) {
    final next = List<Recording>.of(_items);
    final i = next.indexWhere((x) => x.id == r.id);
    if (i >= 0) {
      next[i] = r;
    } else {
      next.insert(0, r);
    }
    next.sort((a, b) => (b.createdAt ?? DateTime(0))
        .compareTo(a.createdAt ?? DateTime(0)));
    _items = next;
    _emit();
  }

  /// The text was edited and already saved elsewhere.
  void setTextLocal(String id, String text) =>
      _replace(id, (r) => r.copyWith(transcript: text));

  /// The recording was deleted and already removed elsewhere.
  void removeLocal(String id) {
    _items = _items.where((r) => r.id != id).toList();
    if (_currentId == id) _currentId = null;
    _emit();
  }

  /// Logout: forget the list on this device (does not touch the server).
  void clear() {
    _loadToken++; // cancels a load that is still running
    _loadingFuture = null;
    _loadingUserId = null;
    _userId = null;
    _loading = false;
    _loaded = false;
    _loadError = null;
    _currentId = null;
    _items = <Recording>[];
    _emit();
  }

  // ---------- helpers ----------

  void _replace(String id, Recording Function(Recording r) change) {
    final index = _items.indexWhere((r) => r.id == id);
    if (index < 0) return;
    final next = List<Recording>.of(_items);
    next[index] = change(next[index]);
    _items = next;
    _emit();
  }

  void _emit() {
    if (!_changes.isClosed) _changes.add(List<Recording>.unmodifiable(_items));
    notifyListeners();
  }
}