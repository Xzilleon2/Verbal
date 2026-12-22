import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:verbal/Controllers/recording_controller.dart';
import 'package:verbal/Models/Recording/recording.dart';
import 'media_segmenter.dart';
import 'transcription_service.dart';
import 'usage_limiter.dart';

// =============================================================================
// DATA STORAGE OVERVIEW
//
//   Local (per account, under <documents>/verbal/<uid>/)
//     transcripts.json                 index of all transcripts (written atomically)
//     audio/<id>.<ext>          copy of the uploaded audio or video
//     transcripts/<id>.json     finished transcript
//     parts/<id>/               finished chunks of an unfinished transcript
//
//   Cloud (Supabase, table `recordings`, one row per transcript)
//     transcript metadata only (no progress, no audio); deletes are soft
//     ('deleted': true) so other devices can react
//     transcript body via RecordingController.saveTranscript / loadTranscript
//
// CRUD MAP
//   Create : TranscriptQueue.add, QueueTranscript.fromCloud, _onCloud / syncFromCloud (adopt)
//   Read   : getters, byId, loadTranscript, _load (restore on startup)
//   Update : retry, pauseAll, saveTranscript, _run (status changes)
//   Delete : remove / _removeLocal
// =============================================================================

enum TranscriptStatus { waiting, uploading, transcribing, done, failed }

/// Why a running transcript was stopped on purpose.
enum _Interrupt { none, requeue, remove }

// -----------------------------------------------------------------------------
// MODEL + SERIALIZATION
// -----------------------------------------------------------------------------

class QueueTranscript {
  final String id;
  final String title;
  final String path; // audio copy in the app folder; empty if made on another device
  final int sizeBytes;
  final DateTime createdAt;

  TranscriptStatus status;
  double progress; // upload progress 0..1
  String? error;
  DateTime? finishedAt;
  double? durationSec;
  String? language;

  // Runtime-only, never saved.
  CancelToken? _token;
  _Interrupt _interrupt = _Interrupt.none;
  double _lastNotified = 0;

  QueueTranscript({
    required this.id,
    required this.title,
    required this.path,
    required this.sizeBytes,
    required this.createdAt,
    this.status = TranscriptStatus.waiting,
    this.progress = 0,
    this.error,
    this.finishedAt,
    this.durationSec,
    this.language,
  });

  bool get isActive =>
      status == TranscriptStatus.waiting ||
      status == TranscriptStatus.uploading ||
      status == TranscriptStatus.transcribing;

  // ---- Local storage (transcripts.json) ----

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'path': path,
        'size': sizeBytes,
        'created': createdAt.millisecondsSinceEpoch,
        'status': status.name,
        'progress': progress,
        'error': error,
        'finished': finishedAt?.millisecondsSinceEpoch,
        'duration': durationSec,
        'language': language,
      };

  factory QueueTranscript.fromJson(Map<String, dynamic> j) => QueueTranscript(
        id: '${j['id']}',
        title: '${j['title']}',
        path: '${j['path']}',
        sizeBytes: (j['size'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            (j['created'] as num?)?.toInt() ?? 0),
        status: TranscriptStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => TranscriptStatus.waiting,
        ),
        progress: (j['progress'] as num?)?.toDouble() ?? 0,
        error: j['error'] as String?,
        finishedAt: j['finished'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((j['finished'] as num).toInt()),
        durationSec: (j['duration'] as num?)?.toDouble(),
        language: j['language'] as String?,
      );

  // ---- Cloud storage (a row of the `recordings` table) ----

  /// Uploading and transcribing both map to 'queued' in the cloud. The keys
  /// are the column names of `recordings`; RecordingController adds `user_id`.
  Map<String, dynamic> toCloud() => {
        'id': id,
        'title': title,
        'size_bytes': sizeBytes,
        'created_at': createdAt.toUtc().toIso8601String(),
        'status': status == TranscriptStatus.done
            ? 'done'
            : status == TranscriptStatus.failed
                ? 'failed'
                : 'queued',
        'error': error,
        'finished_at': finishedAt?.toUtc().toIso8601String(),
        'duration_sec': durationSec,
        'language': language,
      };

  /// A finished transcript from another device (no local audio).
  factory QueueTranscript.fromCloud(Map<String, dynamic> j) => QueueTranscript(
        id: '${j['id']}',
        title: '${j['title'] ?? ''}',
        path: '',
        sizeBytes: (j['size_bytes'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse('${j['created_at']}')?.toLocal() ??
            DateTime.fromMillisecondsSinceEpoch(0),
        status: TranscriptStatus.done,
        progress: 1,
        finishedAt: j['finished_at'] == null
            ? null
            : DateTime.tryParse('${j['finished_at']}')?.toLocal(),
        durationSec: (j['duration_sec'] as num?)?.toDouble(),
        language: j['language'] as String?,
      );
}

// -----------------------------------------------------------------------------
// QUEUE
//
// Singleton that processes one transcript at a time (free-tier rate limits), persists
// transcripts across restarts, and mirrors finished transcripts to Supabase. Call
// `ensureLoaded()` once in main().
//
// A finished transcript holds one upload slot until removed; _reconcileUploads keeps
// the stored slot counter equal to the number of finished transcripts.
// -----------------------------------------------------------------------------

class TranscriptQueue extends ChangeNotifier {
  TranscriptQueue._();
  static final TranscriptQueue instance = TranscriptQueue._();

  final TranscriptionService _service = TranscriptionService();
  final List<QueueTranscript> _transcripts = [];
  QueueTranscript? _running;
  bool _paused = false;
  bool _loaded = false;
  Future<void>? _loading;

  StreamSubscription<List<Map<String, dynamic>>>? _cloudSub;

  /// Transcripts deleted here; a late cloud update must not re-add them.
  final Set<String> _removedIds = {};

  /// The cloud side: every database call of the queue goes through it.
  /// Set once by [attach] (AppData does it). Until then the queue works from
  /// its local copy only.
  RecordingController? _cloud;

  void attach(RecordingController recordings) => _cloud = recordings;

  // -------------------------- READ ---------------------------------------------

  List<QueueTranscript> get transcripts => List.unmodifiable(_transcripts);
  List<QueueTranscript> get active => _transcripts.where((j) => j.isActive).toList();
  List<QueueTranscript> get completed {
    final list = _transcripts.where((j) => j.status == TranscriptStatus.done).toList();
    list.sort((a, b) => (b.finishedAt ?? b.createdAt)
        .compareTo(a.finishedAt ?? a.createdAt));
    return list;
  }

  List<QueueTranscript> get failed =>
      _transcripts.where((j) => j.status == TranscriptStatus.failed).toList();

  bool get paused => _paused;
  bool get loaded => _loaded;

  QueueTranscript? byId(String id) {
    for (final j in _transcripts) {
      if (j.id == id) return j;
    }
    return null;
  }

  /// Reads a finished transcript: local file first, then Supabase (cached
  /// locally on first download).
  Future<Transcript?> loadTranscript(String transcriptId) async {
    try {
      final f = await _transcriptFile(transcriptId);
      if (await f.exists()) {
        return Transcript.fromJson(
            Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
      }
    } catch (_) {}
    final t = await _cloud?.loadTranscript(transcriptId);
    if (t != null) {
      try {
        final f = await _transcriptFile(transcriptId);
        await f.writeAsString(jsonEncode(t.toJson()));
      } catch (_) {}
    }
    return t;
  }

  // ===========================================================================
  // LOCAL STORAGE (files + transcripts.json index)
  // ===========================================================================

  /// One folder per account so users sharing a phone never see each other's data.
  Future<Directory> _root() async {
    final base = await getApplicationDocumentsDirectory();
    final uid = Supabase.instance.client.auth.currentUser?.id ?? 'guest';
    final dir = Directory('${base.path}/verbal/$uid');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _indexFile() async => File('${(await _root()).path}/transcripts.json');

  Future<File> _transcriptFile(String id) async {
    final dir = Directory('${(await _root()).path}/transcripts');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$id.json');
  }

  /// Finished chunks of a transcript that is not done yet.
  Future<Directory> _partsDir(String id) async =>
      Directory('${(await _root()).path}/parts/$id');

  /// Writes the index to a temp file, then renames it, so a crash mid-write
  /// cannot corrupt transcripts.json. Best effort.
  Future<void> _save() async {
    try {
      final f = await _indexFile();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(_transcripts.map((j) => j.toJson()).toList()));
      await tmp.rename(f.path);
    } catch (_) {}
  }

  /// Loads saved transcripts once; safe to call repeatedly.
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _indexFile();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString()) as List;
        for (final raw in data) {
          final transcript = QueueTranscript.fromJson(Map<String, dynamic>.from(raw as Map));
          // Interrupted by app close: queue it again (finished chunks are kept).
          if (transcript.status == TranscriptStatus.uploading ||
              transcript.status == TranscriptStatus.transcribing) {
            transcript.status = TranscriptStatus.waiting;
            transcript.progress = 0;
          }
          // Audio missing: cannot be retried.
          if (transcript.status != TranscriptStatus.done && !await File(transcript.path).exists()) {
            transcript.status = TranscriptStatus.failed;
            transcript.error = 'The audio file is no longer on this device.';
          }
          _transcripts.add(transcript);
        }
      }
    } catch (_) {
      // Corrupt index: start with an empty queue.
    }
    _loaded = true;
    notifyListeners();
    _pump();
  }

  // ===========================================================================
  // ACCOUNTS + CLOUD SYNC (Supabase)
  // ===========================================================================

  /// Call after every login/logout to load that account's own queue.
  Future<void> switchUser() async {
    _cloudSub?.cancel();
    _cloudSub = null;
    _removedIds.clear();
    final r = _running;
    if (r != null) {
      r._interrupt = _Interrupt.requeue;
      r._token?.cancel();
    }
    _transcripts.clear();
    _running = null;
    _loaded = false;
    _loading = null;
    notifyListeners();
    await ensureLoaded();
  }

  /// Call after [switchUser] when logged in. Reconciles local and cloud:
  ///  1. applies deletions made on other devices,
  ///  2. adds transcripts finished on other devices,
  ///  3. drops audio-less copies the cloud no longer lists,
  ///  4. uploads local transcripts the cloud is missing,
  ///  5. repairs the upload-slot counter.
  Future<void> syncFromCloud({List<Map<String, dynamic>>? remote}) async {
    await ensureLoaded();
    _watchCloud();
    remote ??= await _cloud?.fetchTranscripts();
    if (remote == null) return; // offline

    final deletedIds = <String>{};
    final ids = <String>{};
    for (final r in remote) {
      (r['deleted'] == true ? deletedIds : ids).add('${r['id']}');
    }
    bool changed = false;

    // 1. Deleted elsewhere (a running transcript is cancelled; _run refunds its slot).
    for (final id in deletedIds) {
      final j = byId(id);
      if (j != null) await _removeLocal(j, cloud: false);
    }

    // 2. Finished elsewhere.
    for (final r in remote) {
      final id = '${r['id']}';
      if (r['deleted'] == true || r['status'] != 'done') continue;
      if (byId(id) != null || _removedIds.contains(id)) continue;
      _transcripts.add(QueueTranscript.fromCloud(r));
      changed = true;
    }

    // 3. Audio-less copies no longer in the cloud.
    final before = _transcripts.length;
    _transcripts.removeWhere((j) => j.path.isEmpty && !ids.contains(j.id));
    if (_transcripts.length != before) changed = true;

    // 4. Made offline on this device: push to the cloud (never a deleted one).
    for (final j in List<QueueTranscript>.from(_transcripts)) {
      if (j.path.isEmpty || ids.contains(j.id) || deletedIds.contains(j.id)) {
        continue;
      }
      if (j.status == TranscriptStatus.done) {
        final t = await loadTranscript(j.id);
        if (t != null) await _cloud?.saveTranscript(j.id, t);
        await _cloud?.upsertTranscript(j.toCloud());
      } else if (j.status == TranscriptStatus.failed) {
        await _cloud?.upsertTranscript(j.toCloud());
      }
    }

    _cloud?.purgeOldDeleted();

    if (changed) {
      _transcripts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _save();
      notifyListeners();
    }

    await _reconcileUploads();
  }

  /// Sets the stored slot counter to the number of finished transcripts. Skipped while
  /// a transcript runs, since it holds a slot that is not a finished transcript yet.
  Future<void> _reconcileUploads() async {
    if (_running != null) return;
    final int done = _transcripts.where((j) => j.status == TranscriptStatus.done).length;
    await UsageLimiter.instance.syncUploads(done);
  }

  void _watchCloud() {
    _cloudSub?.cancel();
    _cloudSub = (_cloud?.watchTranscripts() ??
            const Stream<List<Map<String, dynamic>>>.empty())
        .listen(
      _onCloud,
      onError: (_) {}, // keep working from the local copy
    );
  }

  /// Live update from Supabase: apply remote deletes, adopt remote finished transcripts.
  Future<void> _onCloud(List<Map<String, dynamic>> remote) async {
    if (!_loaded) return;
    bool changed = false;
    for (final r in remote) {
      final id = '${r['id']}';
      if (r['deleted'] == true) {
        final j = byId(id);
        if (j != null) await _removeLocal(j, cloud: false);
      } else if (r['status'] == 'done' &&
          byId(id) == null &&
          !_removedIds.contains(id)) {
        _transcripts.add(QueueTranscript.fromCloud(r));
        _cloud?.putLocal(Recording.fromMap(r));
        changed = true;
      }
    }
    if (changed) {
      _transcripts.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _save();
      notifyListeners();
    }
  }

  // ------------------------ CREATE ---------------------------------------------

  /// Copies the audio into the app folder, saves the transcript to transcripts.json, mirrors
  /// it to Supabase, and queues it. [deleteSource] removes the original
  /// (for the Record page's temp file).
  Future<QueueTranscript> add({
    required String path,
    required String title,
    bool deleteSource = false,
  }) async {
    await ensureLoaded();
    final String id = DateTime.now().microsecondsSinceEpoch.toString();
    final root = await _root();
    final audioDir = Directory('${root.path}/audio');
    if (!await audioDir.exists()) await audioDir.create(recursive: true);

    final String ext =
        path.contains('.') ? path.substring(path.lastIndexOf('.')) : '.m4a';
    final File copy = await File(path).copy('${audioDir.path}/$id$ext');
    if (deleteSource) {
      try {
        await File(path).delete();
      } catch (_) {}
    }

    final transcript = QueueTranscript(
      id: id,
      title: title,
      path: copy.path,
      sizeBytes: await copy.length(),
      createdAt: DateTime.now(),
    );
    _transcripts.insert(0, transcript);
    await _save(); // local index
    _cloud?.upsertTranscript(transcript.toCloud()); // cloud (not awaited)
    notifyListeners();
    _pump();
    return transcript;
  }

  // ------------------------ UPDATE ---------------------------------------------

  /// Stops starting new transcripts. A running upload is cancelled and re-queued; a
  /// transcript already being transcribed server-side is left to finish.
  void pauseAll() {
    _paused = true;
    final r = _running;
    if (r != null && r.status == TranscriptStatus.uploading) {
      r._interrupt = _Interrupt.requeue;
      r._token?.cancel();
    }
    notifyListeners();
  }

  void resumeAll() {
    _paused = false;
    notifyListeners();
    _pump();
  }

  /// Puts a failed transcript back in the queue.
  void retry(QueueTranscript transcript) {
    if (transcript.status != TranscriptStatus.failed) return;
    transcript.status = TranscriptStatus.waiting;
    transcript.error = null;
    transcript.finishedAt = null;
    transcript.progress = 0;
    _save();
    _cloud?.upsertTranscript(transcript.toCloud());
    notifyListeners();
    _pump();
  }

  /// Overwrites a transcript (Editor page) locally, in the cloud, and in the
  /// recordings list.
  Future<void> saveTranscript(String transcriptId, Transcript t) async {
    final f = await _transcriptFile(transcriptId);
    await f.writeAsString(jsonEncode(t.toJson()));
    _cloud?.saveTranscript(transcriptId, t);
    _cloud?.setTextLocal(transcriptId, t.text);
    notifyListeners();
  }

  /// Deletes the whole local folder of [uid]: audio copies, transcripts and
  /// transcripts.json. For "Delete account", after the account is gone. Best effort.
  Future<void> deleteLocalFolder(String uid) async {
    try {
      final base = await getApplicationDocumentsDirectory();
      final dir = Directory('${base.path}/verbal/$uid');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  // ------------------------ DELETE ---------------------------------------------

  /// Cancels (if running) and deletes a transcript and its files. The cloud copy is
  /// marked deleted so other devices remove it too. Deleting a finished transcript
  /// frees its upload slot; a running transcript is refunded in [_run]'s `finally`.
  Future<void> remove(QueueTranscript transcript) => _removeLocal(transcript, cloud: true);

  /// [cloud] is false when the deletion originated in the cloud, so it is not
  /// written back.
  Future<void> _removeLocal(QueueTranscript transcript, {required bool cloud}) async {
    if (!_transcripts.contains(transcript)) return; // already removed: never free a slot twice

    _removedIds.add(transcript.id);
    if (identical(transcript, _running)) {
      transcript._interrupt = _Interrupt.remove;
      transcript._token?.cancel();
    }
    _transcripts.remove(transcript);
    notifyListeners();
    await _save(); // local index
    if (cloud) _cloud?.deleteTranscript(transcript.id); // cloud soft delete
    _cloud?.removeLocal(transcript.id);

    _reconcileUploads();

    // Local audio, transcript and chunk files.
    try {
      if (transcript.path.isNotEmpty) {
        final a = File(transcript.path);
        if (await a.exists()) await a.delete();
      }
      final t = await _transcriptFile(transcript.id);
      if (await t.exists()) await t.delete();
      final parts = await _partsDir(transcript.id);
      if (await parts.exists()) await parts.delete(recursive: true);
    } catch (_) {}
  }

  // ===========================================================================
  // WORKER (drives status updates and persists results)
  // ===========================================================================

  /// Starts the oldest waiting transcript if nothing is running.
  void _pump() {
    if (!_loaded || _paused || _running != null) return;
    for (final j in _transcripts.reversed) {
      if (j.status == TranscriptStatus.waiting) {
        _run(j);
        return;
      }
    }
  }

  Future<void> _run(QueueTranscript transcript) async {
    _running = transcript;
    transcript.status = TranscriptStatus.uploading;
    transcript.progress = 0;
    transcript._lastNotified = 0;
    transcript.error = null;
    transcript._interrupt = _Interrupt.none;
    transcript._token = CancelToken();
    notifyListeners();

    // Reserve an upload slot (max 10 kept recordings) and daily audio minutes;
    // a limit error becomes a failed transcript with a friendly message.
    final int bytes = transcript.sizeBytes;
    double heldSeconds = 0;
    double sentSeconds = 0;
    bool held = false;
    bool succeeded = false;

    try {
      final segmenter = MediaSegmenter(_service);
      final Directory workDir = await _partsDir(transcript.id);
      final double duration = await segmenter.probeDuration(transcript.path);
      // Only what is not cached from an earlier try.
      heldSeconds = await segmenter.remainingSeconds(workDir, duration);

      await UsageLimiter.instance.reserve(bytes: bytes, seconds: heldSeconds);
      held = true;

      final Transcript t = await segmenter.transcribe(
        File(transcript.path),
        workDir: workDir,
        duration: duration,
        cancelToken: transcript._token,
        onChunkDone: (s) => sentSeconds += s,
        onUploadProgress: (p) {
          transcript.progress = p;
          if (p >= 1 && transcript.status == TranscriptStatus.uploading) {
            transcript.status = TranscriptStatus.transcribing;
            transcript._lastNotified = p;
            notifyListeners();
          } else if (p - transcript._lastNotified >= 0.01) {
            transcript._lastNotified = p;
            notifyListeners();
          }
        },
      );

      // Deleted while transcribing: save nothing; `finally` refunds the slot.
      if (!_transcripts.contains(transcript)) return;

      // Persist the result: local transcript file, transcript state, cloud, list.
      final f = await _transcriptFile(transcript.id);
      await f.writeAsString(jsonEncode(t.toJson()));
      transcript.status = TranscriptStatus.done;
      transcript.progress = 1;
      transcript.finishedAt = DateTime.now();
      transcript.durationSec = t.duration;
      transcript.language = t.language;
      succeeded = true;
      // The chunks are no longer needed.
      try {
        if (await workDir.exists()) await workDir.delete(recursive: true);
      } catch (_) {}
      await _cloud?.saveTranscript(transcript.id, t);
      _cloud?.putLocal(
          Recording.fromMap({...transcript.toCloud(), 'text': t.text}));
    } on TranscriptionException catch (e) {
      _handleStop(transcript, e.message);
    } catch (e) {
      debugPrint('transcription failed: $e');
      _handleStop(transcript, 'Something went wrong. Please try again.');
    } finally {
      if (held && !succeeded) {
        // Cancelled, paused, deleted or failed: give back the slot and the
        // minutes that were not sent.
        await UsageLimiter.instance.refund(
          bytes: bytes,
          seconds:
              (heldSeconds - sentSeconds).clamp(0, heldSeconds).toDouble(),
        );
      }
      _running = null;
      await _save();
      if (_transcripts.contains(transcript)) {
        // Not awaited so offline cannot block the queue. `false` means the transcript
        // was deleted on another device meanwhile.
        (_cloud?.upsertTranscript(transcript.toCloud()) ?? Future<bool>.value(true))
            .then((ok) {
          if (!ok) _removeLocal(transcript, cloud: false);
        });
      }
      notifyListeners();
      _pump();
    }
  }

  void _handleStop(QueueTranscript transcript, String message) {
    switch (transcript._interrupt) {
      case _Interrupt.requeue:
        transcript.status = TranscriptStatus.waiting;
        transcript.progress = 0;
        break;
      case _Interrupt.remove:
        break; // already removed from the list
      case _Interrupt.none:
        transcript.status = TranscriptStatus.failed;
        transcript.error = message;
        transcript.finishedAt = DateTime.now();
        break;
    }
  }
}