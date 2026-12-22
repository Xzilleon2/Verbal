import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'transcription_service.dart';

/// Per-user limits: daily audio time and the number of recordings kept.
///
/// The counters live in the `usage` table. They are changed only by database
/// functions (reserve_usage, adjust_usage, sync_uploads), which lock the row,
/// so several files at once cannot slip past the caps and a user cannot write
/// the counters directly. See 20261221194500_queue_support.sql.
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
  static const int perFileBytes = TranscriptionService.maxImportBytes; // 300 MB

  SupabaseClient get _db => Supabase.instance.client;

  /// Bumped after every successful change to the stored usage. The limit card
  /// listens to this, so it reloads exactly when the write has finished.
  final ValueNotifier<int> changes = ValueNotifier<int>(0);
  void _changed() => changes.value++;

  void _requireUser() {
    if (_db.auth.currentUser == null) {
      throw const TranscriptionException('Please log in to transcribe.');
    }
  }

  /// Rough audio length from the file size (assumes 128 kbps, min 10 s).
  /// The queue now reads the real length; this is only a fallback estimate.
  static double estimateSeconds(int bytes) {
    final s = bytes / 16000;
    return s < 10 ? 10 : s;
  }

  /// Checks the user's allowance and holds one upload slot plus [seconds] of
  /// audio time for this file. Throws a [TranscriptionException] with a
  /// friendly message when over a limit. Holding it first stops several files
  /// uploading at once from slipping past the caps.
  Future<void> reserve({required int bytes, required double seconds}) async {
    _requireUser();
    if (bytes > perFileBytes) {
      throw TranscriptionException(
          'This file is ${(bytes / 1048576).toStringAsFixed(1)} MB. '
          'The limit is ${perFileBytes ~/ 1048576} MB per file.');
    }

    final Map<String, dynamic> r;
    try {
      final res = await _db.rpc('reserve_usage', params: {
        'p_seconds': seconds,
        'p_max_uploads': maxUploads,
        'p_daily_seconds': dailySeconds.toDouble(),
      });
      r = Map<String, dynamic>.from(res as Map);
    } on PostgrestException catch (e) {
      debugPrint('reserve_usage failed: ${e.code} ${e.message}');
      // The function is missing: the queue_support migration was not pushed.
      if (e.code == 'PGRST202' || e.code == '42883') {
        throw const TranscriptionException(
            'Usage limits are not set up on the server yet. '
            'Run the latest database migration.');
      }
      // Signed out or the session expired.
      if (e.code == '28000' || e.code == '401' || e.code == 'PGRST301') {
        throw const TranscriptionException(
            'Your session expired. Please sign in again.');
      }
      throw const TranscriptionException(
          'Could not check your limit. Please try again.');
    } catch (e) {
      debugPrint('reserve_usage failed: $e');
      throw const TranscriptionException(
          'Could not check your limit. Check your connection and try again.');
    }

    if (r['ok'] != true) {
      if (r['reason'] == 'uploads') {
        throw TranscriptionException(
            'Upload limit reached: you can keep $maxUploads recordings. '
            'Delete one to free a slot.');
      }
      final double usedSec = (r['used_seconds'] as num? ?? 0).toDouble();
      final left = (dailySeconds - usedSec).clamp(0, dailySeconds);
      throw TranscriptionException(
          'Daily audio limit reached. This file needs ${_mins(seconds)}. '
          'You have ${_mins(left.toDouble())} left today of '
          '${_mins(dailySeconds.toDouble())}. It resets at midnight UTC.');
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
  /// The database only writes when the stored value is different.
  Future<void> syncUploads(int doneCount) async {
    final int target = doneCount < 0 ? 0 : doneCount;
    try {
      final wrote = await _db.rpc('sync_uploads', params: {'p_target': target});
      if (wrote == true) _changed();
    } catch (e) {
      debugPrint('sync_uploads failed: $e');
      // Best effort. The next sync tries again.
    }
  }

  Future<void> _adjust({
    required double deltaSeconds,
    required int deltaUploads,
  }) async {
    try {
      // The database adjusts upload slots whatever the day, and audio time
      // only for today's counter.
      final wrote = await _db.rpc('adjust_usage', params: {
        'p_delta_seconds': deltaSeconds,
        'p_delta_uploads': deltaUploads,
      });
      if (wrote == true) _changed();
    } catch (e) {
      debugPrint('adjust_usage failed: $e');
      // Best effort. syncUploads repairs the upload counter later.
    }
  }

  /// For showing "12 of 40 min used today" and "7 of 10 uploads" in the UI.
  Future<UsageSnapshot> snapshot() async {
    _requireUser();
    final res = await _db.rpc('get_usage');
    final d = Map<String, dynamic>.from(res as Map);
    return UsageSnapshot(
      usedSeconds: (d['seconds'] as num? ?? 0).toDouble(),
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