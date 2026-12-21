import 'package:flutter/foundation.dart' show protected;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// One transcription of the user: a recorded or imported file and its text.
///
/// The data and the SQL for the `recordings` table, in one class. Every query
/// is `@protected`: only a subclass of [Recording] (the RecordingController)
/// may call it. Screens and other services go through the controller and never
/// query the database themselves.
///
/// The queries throw when they fail. The caller decides what to do.
/// Table, indexes and policies: 20261221181600_create_recordings.sql
class Recording {
  static const String _table = 'recordings';
  static const String _segments = 'recording_segments';

  final String? id;
  final String? userId; // = recordings.user_id = the Supabase auth user id
  final String? title;
  final String? transcript; // full text (column `text`)
  final String? status; // 'done' | 'failed' | 'queued'
  final DateTime? createdAt;
  final DateTime? finishedAt;
  final double? durationSec;
  final String? language;
  final int? sizeBytes;
  final String? error;

  const Recording({
    this.id,
    this.userId,
    this.title,
    this.transcript,
    this.status,
    this.createdAt,
    this.finishedAt,
    this.durationSec,
    this.language,
    this.sizeBytes,
    this.error,
  });

  // ---------- data ----------

  bool get isDone => status == 'done';
  bool get isFailed => status == 'failed';
  bool get isQueued => status == 'queued';

  int get wordCount {
    final t = transcript?.trim() ?? '';
    return t.isEmpty ? 0 : t.split(RegExp(r'\s+')).length;
  }

  /// First characters of the text, for list rows.
  String get preview {
    final t = (transcript ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= 120 ? t : '${t.substring(0, 120)}...';
  }

  /// From a `recordings` row (snake_case column names).
  factory Recording.fromMap(Map<String, dynamic> m) => Recording(
        id: m['id'] as String?,
        userId: m['user_id'] as String?,
        title: m['title'] as String?,
        transcript: m['text'] as String?,
        status: m['status'] as String?,
        createdAt: _date(m['created_at']),
        finishedAt: _date(m['finished_at']),
        durationSec: (m['duration_sec'] as num?)?.toDouble(),
        language: m['language'] as String?,
        sizeBytes: (m['size_bytes'] as num?)?.toInt(),
        error: m['error'] as String?,
      );

  /// The columns the app writes. `id` is left out when null and `created_at`
  /// is always left out: the database sets both.
  Map<String, dynamic> toMap() => {
        if (id != null) 'id': id,
        'user_id': userId,
        'title': title,
        'text': transcript,
        'status': status ?? 'queued',
        'finished_at': finishedAt?.toUtc().toIso8601String(),
        'duration_sec': durationSec,
        'language': language,
        'size_bytes': sizeBytes,
        'error': error,
      };

  Recording copyWith({
    String? userId,
    String? title,
    String? transcript,
    String? status,
    DateTime? finishedAt,
    String? error,
  }) =>
      Recording(
        id: id,
        userId: userId ?? this.userId,
        title: title ?? this.title,
        transcript: transcript ?? this.transcript,
        status: status ?? this.status,
        createdAt: createdAt,
        finishedAt: finishedAt ?? this.finishedAt,
        durationSec: durationSec,
        language: language,
        sizeBytes: sizeBytes,
        error: error ?? this.error,
      );

  /// Reads a date that may be an ISO string (Postgres), milliseconds or a
  /// DateTime.
  static DateTime? _date(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String) return DateTime.tryParse(v)?.toLocal();
    return null;
  }

  // ---------- SQL (protected) ----------

  sb.SupabaseClient get _db => sb.Supabase.instance.client;

  /// All recordings of [userId], newest first.
  @protected
  Future<List<Recording>> selectRecordings(String userId) async {
    final rows = await _db
        .from(_table)
        .select()
        .eq('user_id', userId)
        .eq('deleted', false) // deleted markers are not recordings
        .order('created_at', ascending: false);
    return rows.map<Recording>(Recording.fromMap).toList();
  }

  /// One recording, or null when it does not exist (or is not the user's).
  @protected
  Future<Recording?> selectRecording(String id) async {
    final row = await _db
        .from(_table)
        .select()
        .eq('id', id)
        .eq('deleted', false)
        .maybeSingle();
    return row == null ? null : Recording.fromMap(row);
  }

  /// Creates the row and returns it as saved (with its id and created date).
  /// [recording.userId] must be the signed-in user.
  @protected
  Future<Recording> insertRecording(Recording recording) async {
    final row =
        await _db.from(_table).insert(recording.toMap()).select().single();
    return Recording.fromMap(row);
  }

  @protected
  Future<void> updateTitle(String id, String title) async {
    await _db.from(_table).update({'title': title}).eq('id', id);
  }

  @protected
  Future<void> updateTranscript(String id, String text) async {
    await _db.from(_table).update({'text': text}).eq('id', id);
  }

  /// Soft delete: the text and segments are erased and a small marker stays,
  /// so other devices learn about the deletion and cannot upload it again.
  /// Upsert, so a marker is also written for a row that never reached the
  /// cloud (another device cannot upload it later).
  @protected
  Future<void> markDeleted(String userId, String id) async {
    await _db.from(_segments).delete().eq('recording_id', id);
    await _db.from(_table).upsert({
      'id': id,
      'user_id': userId,
      'deleted': true,
      'deleted_at': DateTime.now().toUtc().toIso8601String(),
      'status': 'deleted',
      'title': null,
      'text': null,
      'error': null,
      'language': null,
    });
  }

  // ---------- SQL for the transcription queue (protected) ----------
  // These work with raw rows (column names as keys) because the queue keeps
  // its own row objects. They also see the `deleted` markers.

  /// Every row of [userId], deleted markers included, newest first.
  @protected
  Future<List<Map<String, dynamic>>> selectTranscriptRows(String userId) async {
    final rows = await _db
        .from(_table)
        .select()
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(300);
    return List<Map<String, dynamic>>.from(rows);
  }

  /// Live version of [selectTranscriptRows]: emits every time any device changes a
  /// row. Needs Realtime on the table (done by the migration).
  @protected
  Stream<List<Map<String, dynamic>>> streamTranscriptRows(String userId) {
    return _db
        .from(_table)
        .stream(primaryKey: ['id'])
        .eq('user_id', userId)
        .order('created_at', ascending: false)
        .limit(300);
  }

  /// True when the row exists and is a deleted marker.
  @protected
  Future<bool> isMarkedDeleted(String id) async {
    final row =
        await _db.from(_table).select('deleted').eq('id', id).maybeSingle();
    return row != null && row['deleted'] == true;
  }

  /// Creates or updates one queue entry (only the columns in [data]).
  @protected
  Future<void> upsertTranscriptRow(String userId, Map<String, dynamic> data) async {
    await _db.from(_table).upsert({...data, 'user_id': userId});
  }

  /// The text columns of one row, or null when there is no such row.
  @protected
  Future<Map<String, dynamic>?> selectTranscriptText(String id) {
    return _db
        .from(_table)
        .select('text, language, duration_sec, deleted')
        .eq('id', id)
        .maybeSingle();
  }

  /// The transcript segments (with word timings) of one recording.
  @protected
  Future<List<dynamic>> selectSegments(String id) async {
    final row = await _db
        .from(_segments)
        .select('segments')
        .eq('recording_id', id)
        .maybeSingle();
    return (row?['segments'] as List?) ?? const [];
  }

  /// Saves the text on the row and the segments in `recording_segments`,
  /// replacing the older ones. Upsert, because the row may not exist yet when
  /// an offline row is synced.
  @protected
  Future<void> upsertTranscriptText(
    String userId,
    String id, {
    required String text,
    required String language,
    required double durationSec,
    required List<dynamic> segments,
  }) async {
    await _db.from(_table).upsert({
      'id': id,
      'user_id': userId,
      'text': text,
      'language': language,
      'duration_sec': durationSec,
    });
    await _db.from(_segments).upsert({
      'recording_id': id,
      'segments': segments,
    });
  }

  /// Removes deleted markers older than [cutoff] for good.
  @protected
  Future<void> deleteMarkersBefore(String userId, DateTime cutoff) async {
    await _db
        .from(_table)
        .delete()
        .eq('user_id', userId)
        .eq('deleted', true)
        .lt('deleted_at', cutoff.toUtc().toIso8601String());
  }

  /// Removes every row of [userId], markers included (the account is going
  /// away). The segments go with them (ON DELETE CASCADE).
  @protected
  Future<void> deleteAllRows(String userId) async {
    await _db.from(_table).delete().eq('user_id', userId);
  }
}