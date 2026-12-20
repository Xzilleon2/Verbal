/// One transcription of the user: a recorded or imported file and its text.
///
/// Filled from the Firestore document `users/{uid}/jobs/{id}`. The app reads
/// these objects (through [AppData]) instead of querying the database.
class Recording {
  final String? id;
  final String? title;
  final String? transcript; // full text
  final String? status; // 'done' | 'failed' | 'queued'
  final DateTime? createdAt;
  final DateTime? finishedAt;
  final double? durationSec;
  final String? language;
  final int? sizeBytes;
  final String? error;

  Recording({
    this.id,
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

  bool get isDone => status == 'done';
  bool get isFailed => status == 'failed';

  int get wordCount {
    final t = transcript?.trim() ?? '';
    return t.isEmpty ? 0 : t.split(RegExp(r'\s+')).length;
  }

  /// First characters of the text, for list rows.
  String get preview {
    final t = (transcript ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    return t.length <= 120 ? t : '${t.substring(0, 120)}...';
  }

  factory Recording.fromMap(Map<String, dynamic> m) => Recording(
        id: m['id'] as String?,
        title: m['title'] as String?,
        transcript: m['text'] as String?,
        status: m['status'] as String?,
        createdAt: _date(m['createdAt']),
        finishedAt: _date(m['finishedAt']),
        durationSec: (m['durationSec'] as num?)?.toDouble(),
        language: m['language'] as String?,
        sizeBytes: (m['sizeBytes'] as num?)?.toInt(),
        error: m['error'] as String?,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'title': title,
        'text': transcript,
        'status': status,
        'createdAt': createdAt?.millisecondsSinceEpoch,
        'finishedAt': finishedAt?.millisecondsSinceEpoch,
        'durationSec': durationSec,
        'language': language,
        'sizeBytes': sizeBytes,
        'error': error,
      };

  Recording copyWith({String? title, String? transcript}) => Recording(
        id: id,
        title: title ?? this.title,
        transcript: transcript ?? this.transcript,
        status: status,
        createdAt: createdAt,
        finishedAt: finishedAt,
        durationSec: durationSec,
        language: language,
        sizeBytes: sizeBytes,
        error: error,
      );
}

DateTime? _date(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
  try {
    return (v as dynamic).toDate() as DateTime;
  } catch (_) {
    return null;
  }
}