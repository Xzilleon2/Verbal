import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:verbal/Services/transcription_service.dart';

/// Stores the user's queue entries and finished transcripts in Firestore so
/// they can be opened on another device.
///
/// Layout (see the data model diagram):
///   users/{uid}/jobs/{jobId}            one queue entry + the full transcript text
///   users/{uid}/jobs/{jobId}/parts/{n}  the transcript segments with word timings,
///                                       150 segments per document
///
/// Deleting is done by MARKING, not by removing the document:
///   {deleted: true, deletedAt: <ms>, status: 'deleted'}  (title, text and
///   transcript parts are erased, only a small marker stays).
/// Why: a plain delete leaves no trace, so another device that still has the
/// file cannot tell "deleted" from "never uploaded" and would upload it again.
/// With the marker every device learns about the deletion (live through
/// [watchJobs], or the next time it syncs) and removes its own copy. Markers
/// older than 30 days are cleaned up by [purgeOldDeleted].
///
/// Every method is best effort: if the phone is offline or Firestore fails,
/// nothing throws and the app keeps working from its local copy.
///
/// pubspec.yaml: cloud_firestore, firebase_auth
class CloudStore {
  CloudStore._();
  static final CloudStore instance = CloudStore._();

  static const int _partSize = 150; // keeps each document far below 1 MiB

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  CollectionReference<Map<String, dynamic>>? get _jobs {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;
    return _db.collection('users').doc(uid).collection('jobs');
  }

  /// Creates or updates one queue entry (no transcript text).
  ///
  /// Returns false when the job was deleted on another device: nothing is
  /// written, so a device with an old copy cannot bring a deleted job back.
  /// Returns true in every other case, also when offline (the write is then
  /// queued by Firestore and sent later).
  Future<bool> upsertJob(Map<String, dynamic> data) async {
    final c = _jobs;
    if (c == null) return true;
    final ref = c.doc('${data['id']}');
    try {
      return await _db.runTransaction<bool>((tx) async {
        final cur = await tx.get(ref);
        if (cur.exists && cur.data()?['deleted'] == true) return false;
        tx.set(ref, data, SetOptions(merge: true));
        return true;
      });
    } catch (_) {
      // Offline or failed: fall back to a normal write that Firestore keeps
      // and sends when the connection is back.
      ref.set(data, SetOptions(merge: true)).catchError((_) {});
      return true;
    }
  }

  /// Newest first. Returns null when the list could not be read.
  Future<List<Map<String, dynamic>>?> fetchJobs() async {
    final c = _jobs;
    if (c == null) return null;
    try {
      final snap = await c.orderBy('createdAt', descending: true).limit(300).get();
      return snap.docs.map((d) => {...d.data(), 'id': d.id}).toList();
    } catch (_) {
      return null;
    }
  }

  /// Live list of the user's jobs (including deleted markers). Emits every
  /// time any device changes a job. Empty stream when nobody is signed in.
  Stream<List<Map<String, dynamic>>> watchJobs() {
    final c = _jobs;
    if (c == null) return const Stream.empty();
    return c
        .orderBy('createdAt', descending: true)
        .limit(300)
        .snapshots()
        .map((s) => s.docs.map((d) => {...d.data(), 'id': d.id}).toList());
  }

  /// Saves the whole transcript: text on the job document, segments in parts.
  /// Replaces any older parts (used again after the user edits the text).
  Future<void> saveTranscript(String jobId, Transcript t) async {
    final c = _jobs;
    if (c == null) return;
    try {
      final ref = c.doc(jobId);
      // Deleted on another device while this one was transcribing: save nothing.
      final cur = await ref.get();
      if (cur.data()?['deleted'] == true) return;
      final old = await ref.collection('parts').get();
      final segs = t.toJson()['segments'] as List;

      final batch = _db.batch();
      for (final d in old.docs) {
        batch.delete(d.reference);
      }
      int n = 0;
      for (int i = 0; i < segs.length; i += _partSize) {
        final end = i + _partSize > segs.length ? segs.length : i + _partSize;
        batch.set(ref.collection('parts').doc(n.toString().padLeft(4, '0')), {
          'n': n,
          'segments': segs.sublist(i, end),
        });
        n++;
      }
      batch.set(
        ref,
        {
          'text': t.text,
          'language': t.language,
          'durationSec': t.duration,
          'partCount': n,
          'transcriptUpdatedAt': DateTime.now().millisecondsSinceEpoch,
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    } catch (_) {}
  }

  /// Rebuilds a transcript from the cloud. Null if it is not there.
  Future<Transcript?> loadTranscript(String jobId) async {
    final c = _jobs;
    if (c == null) return null;
    try {
      final ref = c.doc(jobId);
      final job = (await ref.get()).data();
      if (job == null || job['deleted'] == true || job['text'] == null) return null;
      final parts = await ref.collection('parts').orderBy('n').get();
      final segments = <dynamic>[];
      for (final p in parts.docs) {
        segments.addAll((p.data()['segments'] as List?) ?? const []);
      }
      return Transcript.fromJson({
        'text': job['text'],
        'language': job['language'] ?? '',
        'duration': job['durationSec'] ?? 0,
        'segments': segments,
      });
    } catch (_) {
      return null;
    }
  }

  /// Marks the job as deleted and erases its text and transcript parts.
  /// Other devices see the marker and remove their copies.
  Future<void> deleteJob(String jobId) async {
    final c = _jobs;
    if (c == null) return;
    try {
      final ref = c.doc(jobId);
      final parts = await ref.collection('parts').get();
      final batch = _db.batch();
      for (final d in parts.docs) {
        batch.delete(d.reference);
      }
      batch.set(
        ref,
        {
          'id': jobId,
          'deleted': true,
          'deletedAt': DateTime.now().millisecondsSinceEpoch,
          'status': 'deleted',
          'title': FieldValue.delete(),
          'text': FieldValue.delete(),
          'error': FieldValue.delete(),
          'language': FieldValue.delete(),
          'partCount': FieldValue.delete(),
        },
        SetOptions(merge: true),
      );
      await batch.commit();
    } catch (_) {}
  }

  /// Removes the document and its parts for good (no marker).
  Future<void> _hardDelete(String jobId) async {
    final c = _jobs;
    if (c == null) return;
    try {
      final ref = c.doc(jobId);
      final parts = await ref.collection('parts').get();
      final batch = _db.batch();
      for (final d in parts.docs) {
        batch.delete(d.reference);
      }
      batch.delete(ref);
      await batch.commit();
    } catch (_) {}
  }

  /// Deletes deleted-markers older than [olderThan]. Pass the list that
  /// [fetchJobs] returned.
  Future<void> purgeOldDeleted(
    List<Map<String, dynamic>> remote, {
    Duration olderThan = const Duration(days: 30),
  }) async {
    final cutoff = DateTime.now().subtract(olderThan).millisecondsSinceEpoch;
    for (final r in remote) {
      if (r['deleted'] != true) continue;
      final at = (r['deletedAt'] as num?)?.toInt() ?? 0;
      if (at < cutoff) await _hardDelete('${r['id']}');
    }
  }

  /// For "Delete account" (UserRepository.deleteEverything): removes every job
  /// completely, markers included, because the account is going away.
  Future<void> deleteAllJobs() async {
    final c = _jobs;
    if (c == null) return;
    try {
      final jobs = await c.get();
      for (final j in jobs.docs) {
        await _hardDelete(j.id);
      }
    } catch (_) {}
  }
}