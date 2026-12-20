import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'transcription_service.dart';

/// Per-user limits, so one person cannot use up Groq's shared daily limit.
///
/// Two separate limits:
///
/// 1. AUDIO TIME (resets every UTC day)
///    Groq's limit is for the whole organisation: 28,800 audio-seconds a day.
///    per user = 28,800 x 0.85 safety / 10 expected users = 2,448 s (~40 min)
///    10 users x 40 min = 24,000 s, which stays under Groq's limit even if
///    everyone hits their cap. Change [expectedUsers] as your app grows.
///
/// 2. UPLOAD SLOTS (never resets by itself)
///    Each user can keep [maxUploads] transcribed files (10) in total. A slot
///    is used when a file is accepted and freed when:
///      - the upload is cancelled or fails ([refund]), or
///      - the user deletes a finished recording ([release]).
///    [syncUploads] repairs the counter so it always matches the number of
///    finished recordings the user really has.
///
/// Stored in Firestore at `usage/{uid}` = {day, seconds, uploads}.
/// `day` and `seconds` belong together (daily). `uploads` is independent.
///
/// The UI can listen to [changes] and reload whenever the stored usage changes.
class UsageLimiter {
  UsageLimiter._();
  static final UsageLimiter instance = UsageLimiter._();

  // ---- tune these ----
  static const int groqDailySeconds = 28800; // Groq whisper limit, per day
  static const int expectedUsers = 10;
  static const double safety = 0.85; // keep 15% free for retries and rounding

  static const int dailySeconds =
      (groqDailySeconds * safety) ~/ expectedUsers; // 2,448 s (~40 min)
  static const int maxUploads = 10; // files a user can keep at once
  static const int perFileBytes = TranscriptionService.maxBytes; // 25 MB

  FirebaseFirestore get _db => FirebaseFirestore.instance;

  /// Bumped after every successful change to the stored usage. The limit card
  /// listens to this, so it reloads exactly when the write has finished.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  void _changed() => changes.value++;

  /// Groq resets by UTC day, so the audio time does too.
  String get _today => DateTime.now().toUtc().toIso8601String().substring(0, 10);

  DocumentReference<Map<String, dynamic>> _ref(String uid) =>
      _db.collection('usage').doc(uid);

  String get _uid {
    final u = FirebaseAuth.instance.currentUser;
    if (u == null) {
      throw const TranscriptionException('Please log in to transcribe.');
    }
    return u.uid;
  }

  /// Rough audio length from the file size (assumes 128 kbps, min 10 s).
  static double estimateSeconds(int bytes) {
    final s = bytes / 16000;
    return s < 10 ? 10 : s;
  }

  /// Checks the user's allowance and holds one upload slot plus [seconds] of
  /// audio time for this file. Throws a [TranscriptionException] with a
  /// friendly message when over a limit. Holding it first stops several files
  /// uploading at once from slipping past the caps.
  Future<void> reserve({required int bytes, required double seconds}) async {
    final String uid = _uid;
    if (bytes > perFileBytes) {
      throw TranscriptionException(
          'This file is ${(bytes / 1048576).toStringAsFixed(1)} MB. '
          'The limit is ${perFileBytes ~/ 1048576} MB per file.');
    }
    final ref = _ref(uid);
    try {
      await _db.runTransaction((tx) async {
        final d = (await tx.get(ref)).data() ?? const {};
        final bool sameDay = d['day'] == _today;

        // Audio time is daily: a new day starts from zero.
        final double usedSec = sameDay ? (d['seconds'] as num? ?? 0).toDouble() : 0;
        // Upload slots are NOT daily: always carried over.
        final int usedUploads = (d['uploads'] as num? ?? 0).toInt();

        if (usedUploads >= maxUploads) {
          throw TranscriptionException(
              'Upload limit reached: you can keep $maxUploads recordings. '
              'Delete one to free a slot.');
        }
        if (usedSec + seconds > dailySeconds) {
          final left = (dailySeconds - usedSec).clamp(0, dailySeconds);
          throw TranscriptionException(
              'Daily audio limit reached. You have ${_mins(left.toDouble())} left '
              'today of ${_mins(dailySeconds.toDouble())}. '
              'It resets at midnight UTC.');
        }
        tx.set(ref, {
          'day': _today,
          'seconds': usedSec + seconds,
          'uploads': usedUploads + 1,
        });
      });
    } on FirebaseException {
      throw const TranscriptionException(
          'Could not check your limit. Check your connection and try again.');
    }
    _changed();
  }

  /// Replaces the estimate with the real audio length after a success.
  /// The upload slot stays used.
  Future<void> settle({
    required int bytes,
    required double reservedSeconds,
    required double actualSeconds,
  }) =>
      _adjust(deltaSeconds: actualSeconds - reservedSeconds, deltaUploads: 0);

  /// Gives the held allowance back (upload cancelled, or it failed): the
  /// audio time and the upload slot.
  Future<void> refund({required int bytes, required double seconds}) =>
      _adjust(deltaSeconds: -seconds, deltaUploads: -1);

  /// Frees one upload slot after the user deletes a finished recording.
  /// Audio time already used today is NOT given back.
  Future<void> release() => _adjust(deltaSeconds: 0, deltaUploads: -1);

  /// Sets the upload counter to [doneCount], the number of finished
  /// recordings the user really has. Repairs a stale or drifted counter (for
  /// example after an offline delete, or leftovers from an older version).
  /// Only writes when the stored value is different.
  Future<void> syncUploads(int doneCount) async {
    final int target = doneCount < 0 ? 0 : doneCount;
    try {
      final ref = _ref(_uid);
      bool wrote = false;
      await _db.runTransaction((tx) async {
        final d = (await tx.get(ref)).data();
        final int current = (d?['uploads'] as num? ?? 0).toInt();
        if (d != null && current == target) return;
        tx.set(ref, {'uploads': target}, SetOptions(merge: true));
        wrote = true;
      });
      if (wrote) _changed();
    } catch (_) {
      // Best effort. The next sync tries again.
    }
  }

  Future<void> _adjust({
    required double deltaSeconds,
    required int deltaUploads,
  }) async {
    try {
      final ref = _ref(_uid);
      bool wrote = false;
      await _db.runTransaction((tx) async {
        final d = (await tx.get(ref)).data();
        if (d == null) return;
        final update = <String, dynamic>{};

        // Upload slots are always adjusted, whatever the day.
        if (deltaUploads != 0) {
          final u = ((d['uploads'] as num? ?? 0) + deltaUploads).toInt();
          update['uploads'] = u < 0 ? 0 : u;
        }
        // Audio time is only adjusted for today's counter.
        if (deltaSeconds != 0 && d['day'] == _today) {
          final s = ((d['seconds'] as num? ?? 0) + deltaSeconds).toDouble();
          update['seconds'] = s < 0 ? 0 : s;
        }
        if (update.isNotEmpty) {
          tx.update(ref, update);
          wrote = true;
        }
      });
      if (wrote) _changed();
    } catch (_) {
      // Best effort. syncUploads repairs the upload counter later.
    }
  }

  /// For showing "12 of 40 min used today" and "7 of 10 uploads" in the UI.
  Future<UsageSnapshot> snapshot() async {
    final d = (await _ref(_uid).get()).data() ?? const {};
    final bool sameDay = d['day'] == _today;
    return UsageSnapshot(
      usedSeconds: sameDay ? (d['seconds'] as num? ?? 0).toDouble() : 0,
      usedUploads: (d['uploads'] as num? ?? 0).toInt(),
    );
  }

  static String _mins(double s) => '${(s / 60).toStringAsFixed(1)} min';
}

class UsageSnapshot {
  final double usedSeconds;
  final int usedUploads;
  const UsageSnapshot({required this.usedSeconds, required this.usedUploads});

  int get uploadsLeft =>
      (UsageLimiter.maxUploads - usedUploads).clamp(0, UsageLimiter.maxUploads);

  double get limitSeconds => UsageLimiter.dailySeconds.toDouble();
  double get remainingSeconds =>
      (limitSeconds - usedSeconds).clamp(0, limitSeconds).toDouble();
  double get fractionUsed => (usedSeconds / limitSeconds).clamp(0, 1).toDouble();
}