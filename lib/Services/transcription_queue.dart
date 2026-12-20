import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:verbal/Models/recording.dart';
import 'package:verbal/Services/app_data.dart';
import 'package:verbal/Database/cloud_store.dart';
import 'transcription_service.dart';
import 'usage_limiter.dart';

// =============================================================================
// DATA STORAGE OVERVIEW
//
//   Local (per account, under <documents>/verbal/<uid>/)
//     jobs.json                 index of all jobs (written atomically)
//     audio/<id>.<ext>          copy of the uploaded audio
//     transcripts/<id>.json     finished transcript
//
//   Cloud (Firestore, users/{uid}/jobs/{id})
//     job metadata only (no progress, no audio); deletes are soft
//     ('deleted': true) so other devices can react
//     transcript body via CloudStore.saveTranscript / loadTranscript
//
// CRUD MAP
//   Create : JobQueue.add, QueueJob.fromCloud, _onCloud / syncFromCloud (adopt)
//   Read   : getters, byId, loadTranscript, _load (restore on startup)
//   Update : retry, pauseAll, saveTranscript, _run (status changes)
//   Delete : remove / _removeLocal
// =============================================================================

enum JobStatus { waiting, uploading, transcribing, done, failed }

/// Why a running job was stopped on purpose.
enum _Interrupt { none, requeue, remove }

// -----------------------------------------------------------------------------
// MODEL + SERIALIZATION
// -----------------------------------------------------------------------------

class QueueJob {
  final String id;
  final String title;
  final String path; // audio copy in the app folder; empty if made on another device
  final int sizeBytes;
  final DateTime createdAt;

  JobStatus status;
  double progress; // upload progress 0..1
  String? error;
  DateTime? finishedAt;
  double? durationSec;
  String? language;

  // Runtime-only, never saved.
  CancelToken? _token;
  _Interrupt _interrupt = _Interrupt.none;
  double _lastNotified = 0;

  QueueJob({
    required this.id,
    required this.title,
    required this.path,
    required this.sizeBytes,
    required this.createdAt,
    this.status = JobStatus.waiting,
    this.progress = 0,
    this.error,
    this.finishedAt,
    this.durationSec,
    this.language,
  });

  bool get isActive =>
      status == JobStatus.waiting ||
      status == JobStatus.uploading ||
      status == JobStatus.transcribing;

  // ---- Local storage (jobs.json) ----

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

  factory QueueJob.fromJson(Map<String, dynamic> j) => QueueJob(
        id: '${j['id']}',
        title: '${j['title']}',
        path: '${j['path']}',
        sizeBytes: (j['size'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            (j['created'] as num?)?.toInt() ?? 0),
        status: JobStatus.values.firstWhere(
          (s) => s.name == j['status'],
          orElse: () => JobStatus.waiting,
        ),
        progress: (j['progress'] as num?)?.toDouble() ?? 0,
        error: j['error'] as String?,
        finishedAt: j['finished'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((j['finished'] as num).toInt()),
        durationSec: (j['duration'] as num?)?.toDouble(),
        language: j['language'] as String?,
      );

  // ---- Cloud storage (Firestore document) ----

  /// Uploading and transcribing both map to 'queued' in the cloud.
  Map<String, dynamic> toCloud() => {
        'id': id,
        'title': title,
        'sizeBytes': sizeBytes,
        'createdAt': createdAt.millisecondsSinceEpoch,
        'status': status == JobStatus.done
            ? 'done'
            : status == JobStatus.failed
                ? 'failed'
                : 'queued',
        'error': error,
        'finishedAt': finishedAt?.millisecondsSinceEpoch,
        'durationSec': durationSec,
        'language': language,
      };

  /// A finished job from another device (no local audio).
  factory QueueJob.fromCloud(Map<String, dynamic> j) => QueueJob(
        id: '${j['id']}',
        title: '${j['title']}',
        path: '',
        sizeBytes: (j['sizeBytes'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
            (j['createdAt'] as num?)?.toInt() ?? 0),
        status: JobStatus.done,
        progress: 1,
        finishedAt: j['finishedAt'] == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch((j['finishedAt'] as num).toInt()),
        durationSec: (j['durationSec'] as num?)?.toDouble(),
        language: j['language'] as String?,
      );
}

// -----------------------------------------------------------------------------
// QUEUE
//
// Singleton that processes one job at a time (free-tier rate limits), persists
// jobs across restarts, and mirrors finished jobs to Firestore. Call
// `ensureLoaded()` once in main().
//
// A finished job holds one upload slot until removed; _reconcileUploads keeps
// the stored slot counter equal to the number of finished jobs.
// -----------------------------------------------------------------------------

class JobQueue extends ChangeNotifier {
  JobQueue._();
  static final JobQueue instance = JobQueue._();

  final TranscriptionService _service = TranscriptionService();
  final List<QueueJob> _jobs = [];
  QueueJob? _running;
  bool _paused = false;
  bool _loaded = false;
  Future<void>? _loading;

  StreamSubscription<List<Map<String, dynamic>>>? _cloudSub;

  /// Jobs deleted here; a late cloud update must not re-add them.
  final Set<String> _removedIds = {};

  // -------------------------- READ ---------------------------------------------

  List<QueueJob> get jobs => List.unmodifiable(_jobs);
  List<QueueJob> get active => _jobs.where((j) => j.isActive).toList();
  List<QueueJob> get completed {
    final list = _jobs.where((j) => j.status == JobStatus.done).toList();
    list.sort((a, b) => (b.finishedAt ?? b.createdAt)
        .compareTo(a.finishedAt ?? a.createdAt));
    return list;
  }

  List<QueueJob> get failed =>
      _jobs.where((j) => j.status == JobStatus.failed).toList();

  bool get paused => _paused;
  bool get loaded => _loaded;

  QueueJob? byId(String id) {
    for (final j in _jobs) {
      if (j.id == id) return j;
    }
    return null;
  }

  /// Reads a finished transcript: local file first, then Firestore (cached
  /// locally on first download).
  Future<Transcript?> loadTranscript(String jobId) async {
    try {
      final f = await _transcriptFile(jobId);
      if (await f.exists()) {
        return Transcript.fromJson(
            Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
      }
    } catch (_) {}
    final t = await CloudStore.instance.loadTranscript(jobId);
    if (t != null) {
      try {
        final f = await _transcriptFile(jobId);
        await f.writeAsString(jsonEncode(t.toJson()));
      } catch (_) {}
    }
    return t;
  }

  // ===========================================================================
  // LOCAL STORAGE (files + jobs.json index)
  // ===========================================================================

  /// One folder per account so users sharing a phone never see each other's data.
  Future<Directory> _root() async {
    final base = await getApplicationDocumentsDirectory();
    final uid = FirebaseAuth.instance.currentUser?.uid ?? 'guest';
    final dir = Directory('${base.path}/verbal/$uid');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _indexFile() async => File('${(await _root()).path}/jobs.json');

  Future<File> _transcriptFile(String id) async {
    final dir = Directory('${(await _root()).path}/transcripts');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$id.json');
  }

  /// Writes the index to a temp file, then renames it, so a crash mid-write
  /// cannot corrupt jobs.json. Best effort.
  Future<void> _save() async {
    try {
      final f = await _indexFile();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode(_jobs.map((j) => j.toJson()).toList()));
      await tmp.rename(f.path);
    } catch (_) {}
  }

  /// Loads saved jobs once; safe to call repeatedly.
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _indexFile();
      if (await f.exists()) {
        final data = jsonDecode(await f.readAsString()) as List;
        for (final raw in data) {
          final job = QueueJob.fromJson(Map<String, dynamic>.from(raw as Map));
          // Interrupted by app close: start over.
          if (job.status == JobStatus.uploading ||
              job.status == JobStatus.transcribing) {
            job.status = JobStatus.waiting;
            job.progress = 0;
          }
          // Audio missing: cannot be retried.
          if (job.status != JobStatus.done && !await File(job.path).exists()) {
            job.status = JobStatus.failed;
            job.error = 'The audio file is no longer on this device.';
          }
          _jobs.add(job);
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
  // ACCOUNTS + CLOUD SYNC (Firestore)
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
    _jobs.clear();
    _running = null;
    _loaded = false;
    _loading = null;
    notifyListeners();
    await ensureLoaded();
  }

  /// Call after [switchUser] when logged in. Reconciles local and cloud:
  ///  1. applies deletions made on other devices,
  ///  2. adds jobs finished on other devices,
  ///  3. drops audio-less copies the cloud no longer lists,
  ///  4. uploads local jobs the cloud is missing,
  ///  5. repairs the upload-slot counter.
  Future<void> syncFromCloud({List<Map<String, dynamic>>? remote}) async {
    await ensureLoaded();
    _watchCloud();
    remote ??= await CloudStore.instance.fetchJobs();
    if (remote == null) return; // offline

    final deletedIds = <String>{};
    final ids = <String>{};
    for (final r in remote) {
      (r['deleted'] == true ? deletedIds : ids).add('${r['id']}');
    }
    bool changed = false;

    // 1. Deleted elsewhere (a running job is cancelled; _run refunds its slot).
    for (final id in deletedIds) {
      final j = byId(id);
      if (j != null) await _removeLocal(j, cloud: false);
    }

    // 2. Finished elsewhere.
    for (final r in remote) {
      final id = '${r['id']}';
      if (r['deleted'] == true || r['status'] != 'done') continue;
      if (byId(id) != null || _removedIds.contains(id)) continue;
      _jobs.add(QueueJob.fromCloud(r));
      changed = true;
    }

    // 3. Audio-less copies no longer in the cloud.
    final before = _jobs.length;
    _jobs.removeWhere((j) => j.path.isEmpty && !ids.contains(j.id));
    if (_jobs.length != before) changed = true;

    // 4. Made offline on this device: push to the cloud (never a deleted one).
    for (final j in List<QueueJob>.from(_jobs)) {
      if (j.path.isEmpty || ids.contains(j.id) || deletedIds.contains(j.id)) {
        continue;
      }
      if (j.status == JobStatus.done) {
        final t = await loadTranscript(j.id);
        if (t != null) await CloudStore.instance.saveTranscript(j.id, t);
        await CloudStore.instance.upsertJob(j.toCloud());
      } else if (j.status == JobStatus.failed) {
        await CloudStore.instance.upsertJob(j.toCloud());
      }
    }

    CloudStore.instance.purgeOldDeleted(remote);

    if (changed) {
      _jobs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _save();
      notifyListeners();
    }

    await _reconcileUploads();
  }

  /// Sets the stored slot counter to the number of finished jobs. Skipped while
  /// a job runs, since it holds a slot that is not a finished job yet.
  Future<void> _reconcileUploads() async {
    if (_running != null) return;
    final int done = _jobs.where((j) => j.status == JobStatus.done).length;
    await UsageLimiter.instance.syncUploads(done);
  }

  void _watchCloud() {
    _cloudSub?.cancel();
    _cloudSub = CloudStore.instance.watchJobs().listen(
      _onCloud,
      onError: (_) {}, // keep working from the local copy
    );
  }

  /// Live update from Firestore: apply remote deletes, adopt remote finished jobs.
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
        _jobs.add(QueueJob.fromCloud(r));
        AppData.instance.putRecording(Recording.fromMap(r));
        changed = true;
      }
    }
    if (changed) {
      _jobs.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      await _save();
      notifyListeners();
    }
  }

  // ------------------------ CREATE ---------------------------------------------

  /// Copies the audio into the app folder, saves the job to jobs.json, mirrors
  /// it to Firestore, and queues it. [deleteSource] removes the original
  /// (for the Record page's temp file).
  Future<QueueJob> add({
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

    final job = QueueJob(
      id: id,
      title: title,
      path: copy.path,
      sizeBytes: await copy.length(),
      createdAt: DateTime.now(),
    );
    _jobs.insert(0, job);
    await _save(); // local index
    CloudStore.instance.upsertJob(job.toCloud()); // cloud (not awaited)
    notifyListeners();
    _pump();
    return job;
  }

  // ------------------------ UPDATE ---------------------------------------------

  /// Stops starting new jobs. A running upload is cancelled and re-queued; a
  /// job already being transcribed server-side is left to finish.
  void pauseAll() {
    _paused = true;
    final r = _running;
    if (r != null && r.status == JobStatus.uploading) {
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

  /// Puts a failed job back in the queue.
  void retry(QueueJob job) {
    if (job.status != JobStatus.failed) return;
    job.status = JobStatus.waiting;
    job.error = null;
    job.finishedAt = null;
    job.progress = 0;
    _save();
    CloudStore.instance.upsertJob(job.toCloud());
    notifyListeners();
    _pump();
  }

  /// Overwrites a transcript (Editor page) locally, in the cloud, and in AppData.
  Future<void> saveTranscript(String jobId, Transcript t) async {
    final f = await _transcriptFile(jobId);
    await f.writeAsString(jsonEncode(t.toJson()));
    CloudStore.instance.saveTranscript(jobId, t);
    AppData.instance.setTranscript(jobId, t.text);
    notifyListeners();
  }

  // ------------------------ DELETE ---------------------------------------------

  /// Cancels (if running) and deletes a job and its files. The cloud copy is
  /// marked deleted so other devices remove it too. Deleting a finished job
  /// frees its upload slot; a running job is refunded in [_run]'s `finally`.
  Future<void> remove(QueueJob job) => _removeLocal(job, cloud: true);

  /// [cloud] is false when the deletion originated in the cloud, so it is not
  /// written back.
  Future<void> _removeLocal(QueueJob job, {required bool cloud}) async {
    if (!_jobs.contains(job)) return; // already removed: never free a slot twice

    _removedIds.add(job.id);
    if (identical(job, _running)) {
      job._interrupt = _Interrupt.remove;
      job._token?.cancel();
    }
    _jobs.remove(job);
    notifyListeners();
    await _save(); // local index
    if (cloud) CloudStore.instance.deleteJob(job.id); // cloud soft delete
    AppData.instance.removeRecording(job.id);

    _reconcileUploads();

    // Local audio + transcript files.
    try {
      if (job.path.isNotEmpty) {
        final a = File(job.path);
        if (await a.exists()) await a.delete();
      }
      final t = await _transcriptFile(job.id);
      if (await t.exists()) await t.delete();
    } catch (_) {}
  }

  // ===========================================================================
  // WORKER (drives status updates and persists results)
  // ===========================================================================

  /// Starts the oldest waiting job if nothing is running.
  void _pump() {
    if (!_loaded || _paused || _running != null) return;
    for (final j in _jobs.reversed) {
      if (j.status == JobStatus.waiting) {
        _run(j);
        return;
      }
    }
  }

  Future<void> _run(QueueJob job) async {
    _running = job;
    job.status = JobStatus.uploading;
    job.progress = 0;
    job._lastNotified = 0;
    job.error = null;
    job._interrupt = _Interrupt.none;
    job._token = CancelToken();
    notifyListeners();

    // Reserve an upload slot (max 10 kept recordings) and daily audio minutes;
    // a limit error becomes a failed job with a friendly message.
    final int bytes = job.sizeBytes;
    final double heldSeconds = UsageLimiter.estimateSeconds(bytes);
    bool held = false;
    bool succeeded = false;

    try {
      await UsageLimiter.instance.reserve(bytes: bytes, seconds: heldSeconds);
      held = true;

      final Transcript t = await _service.transcribe(
        File(job.path),
        cancelToken: job._token,
        onUploadProgress: (p) {
          job.progress = p;
          if (p >= 1 && job.status == JobStatus.uploading) {
            job.status = JobStatus.transcribing;
            job._lastNotified = p;
            notifyListeners();
          } else if (p - job._lastNotified >= 0.01) {
            job._lastNotified = p;
            notifyListeners();
          }
        },
      );

      // Deleted while transcribing: save nothing; `finally` refunds the slot.
      if (!_jobs.contains(job)) return;

      // Persist the result: local transcript file, job state, cloud, AppData.
      final f = await _transcriptFile(job.id);
      await f.writeAsString(jsonEncode(t.toJson()));
      job.status = JobStatus.done;
      job.progress = 1;
      job.finishedAt = DateTime.now();
      job.durationSec = t.duration;
      job.language = t.language;
      succeeded = true;
      await UsageLimiter.instance.settle(
          bytes: bytes, reservedSeconds: heldSeconds, actualSeconds: t.duration);
      await CloudStore.instance.saveTranscript(job.id, t);
      AppData.instance.putRecording(
          Recording.fromMap({...job.toCloud(), 'text': t.text}));
    } on TranscriptionException catch (e) {
      _handleStop(job, e.message);
    } catch (e) {
      _handleStop(job, 'Something went wrong. Please try again.');
    } finally {
      if (held && !succeeded) {
        // Cancelled, paused, deleted or failed: give back the slot and minutes.
        await UsageLimiter.instance.refund(bytes: bytes, seconds: heldSeconds);
      }
      _running = null;
      await _save();
      if (_jobs.contains(job)) {
        // Not awaited so offline cannot block the queue. `false` means the job
        // was deleted on another device meanwhile.
        CloudStore.instance.upsertJob(job.toCloud()).then((ok) {
          if (!ok) _removeLocal(job, cloud: false);
        });
      }
      notifyListeners();
      _pump();
    }
  }

  void _handleStop(QueueJob job, String message) {
    switch (job._interrupt) {
      case _Interrupt.requeue:
        job.status = JobStatus.waiting;
        job.progress = 0;
        break;
      case _Interrupt.remove:
        break; // already removed from the list
      case _Interrupt.none:
        job.status = JobStatus.failed;
        job.error = message;
        job.finishedAt = DateTime.now();
        break;
    }
  }
}