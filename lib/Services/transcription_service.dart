import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

/// One place a file can be sent. It must be OpenAI-compatible.
class _Backend {
  const _Backend(this.endpoint, this.apiKey, this.model);

  final String endpoint;
  final String apiKey;
  final String model;

  String get id => '$endpoint|$model';
}

class TranscriptionService {
  TranscriptionService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const String _groqEndpoint =
      'https://api.groq.com/openai/v1/audio/transcriptions';

  /// Free tier limit for ONE request (check Groq's docs, limits can change).
  static const int maxBytes = 25 * 1024 * 1024;

  /// Largest file the user can import. MediaSegmenter splits it into requests
  /// that stay under [maxBytes].
  static const int maxImportBytes = 300 * 1024 * 1024;

  static const String model = 'whisper-large-v3-turbo';
  static const String backupModel = 'whisper-large-v3';

  /// Models that hit a limit, and when each can be tried again.
  static final Map<String, DateTime> _blockedUntil = {};

  static String _env(String key, [String fallback = '']) {
    final String value = dotenv.env[key]?.trim() ?? '';
    return value.isEmpty ? fallback : value;
  }

  /// In order of preference. With no BACKUP_* values in .env, the backup is
  /// Groq's other Whisper model on the same key.
  static List<_Backend> get _backends {
    final String key = _env('GROQ_API_KEY');
    final String backupUrl = _env('BACKUP_API_URL', _groqEndpoint);
    // Never send the Groq key to a different company.
    final String backupKey =
        _env('BACKUP_API_KEY', backupUrl == _groqEndpoint ? key : '');

    return [
      if (key.isNotEmpty) _Backend(_groqEndpoint, key, model),
      if (backupKey.isNotEmpty)
        _Backend(backupUrl, backupKey, _env('BACKUP_MODEL', backupModel)),
    ];
  }

  /// Uploads [file] (at most [maxBytes]) and returns the transcript. If the
  /// first model is rate limited or down, the next one is used.
  ///
  /// [language] is an ISO-639-1 code such as 'en'. Leave null to auto-detect.
  /// [onUploadProgress] receives 0..1 while the file is being sent, use it for
  /// the Queue / Processing progress bar.
  Future<Transcript> transcribe(
    File file, {
    String? language,
    void Function(double progress)? onUploadProgress,
    CancelToken? cancelToken,
  }) async {
    final List<_Backend> backends = _backends;
    if (backends.isEmpty) {
      throw const TranscriptionException(
          'Missing GROQ_API_KEY. Add it to your .env file.');
    }

    final int size = await file.length();
    if (size > maxBytes) {
      throw TranscriptionException(
          'This part is ${(size / 1048576).toStringAsFixed(1)} MB. '
          'The free tier accepts up to 25 MB per upload.');
    }

    DioException? lastError;

    for (final _Backend backend in backends) {
      final DateTime? until = _blockedUntil[backend.id];
      if (until != null && until.isAfter(DateTime.now())) continue;

      // A FormData can only be sent once, so build a new one per attempt.
      final form = FormData.fromMap({
        'file': await MultipartFile.fromFile(
          file.path,
          filename: file.uri.pathSegments.last,
        ),
        'model': backend.model,
        'response_format': 'verbose_json',
        'timestamp_granularities[]': ['word', 'segment'],
        if (language != null) 'language': language,
      });

      try {
        final res = await _dio.post<Map<String, dynamic>>(
          backend.endpoint,
          data: form,
          cancelToken: cancelToken,
          options: Options(
            headers: {'Authorization': 'Bearer ${backend.apiKey}'},
            // Transcribing a long file can take a while.
            receiveTimeout: const Duration(minutes: 10),
            sendTimeout: const Duration(minutes: 10),
          ),
          onSendProgress: (sent, total) {
            if (total > 0) onUploadProgress?.call(sent / total);
          },
        );
        return Transcript.fromGroq(res.data ?? const {});
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) {
          throw const TranscriptionException('Cancelled.');
        }
        final int code = e.response?.statusCode ?? 0;
        if (code == 429) {
          final double? secs =
              double.tryParse(e.response?.headers.value('retry-after') ?? '');
          _blockedUntil[backend.id] =
              DateTime.now().add(Duration(seconds: secs?.ceil() ?? 60));
        } else if (code < 500) {
          // No connection, or a bad request or key: report it.
          throw _failure(e);
        }
        lastError = e;
      }
    }

    // Nothing worked. If any model is rate limited, say when to come back.
    final DateTime now = DateTime.now();
    final List<Duration> waits = [
      for (final b in backends)
        if (_blockedUntil[b.id]?.isAfter(now) ?? false)
          _blockedUntil[b.id]!.difference(now),
    ]..sort();

    if (waits.isNotEmpty) {
      throw TranscriptionException(
          'Rate limit reached. Wait a while and try again.',
          retryAfter: waits.first);
    }
    throw _failure(lastError!);
  }

  static TranscriptionException _failure(DioException e) {
    final data = e.response?.data;
    final String detail = data is Map && data['error'] is Map
        ? '${data['error']['message']}'
        : (e.message ?? 'Network error');
    return TranscriptionException(
        'Transcription failed (${e.response?.statusCode}): $detail');
  }
}

class TranscriptionException implements Exception {
  final String message;

  /// Set on rate limits: how long the server asks us to wait.
  final Duration? retryAfter;

  const TranscriptionException(this.message, {this.retryAfter});

  @override
  String toString() => message;
}

// ---------- models ----------

/// One word with timing. Feeds the Transcript page highlight and tap-to-seek.
class TWord {
  final String text;
  final double start; // seconds
  final double end;
  const TWord(this.text, this.start, this.end);

  Map<String, dynamic> toJson() => {'t': text, 's': start, 'e': end};
  factory TWord.fromJson(Map<String, dynamic> j) => TWord(
      '${j['t']}', (j['s'] as num).toDouble(), (j['e'] as num).toDouble());
}

/// A block of text (a sentence or short paragraph) with its words.
/// Whisper on Groq does not label speakers, so [speaker] stays null until you
/// add a diarization step or let the user label segments in the Speakers page.
class TSegment {
  final double start;
  final double end;
  final String text;
  final List<TWord> words;
  String? speaker;
  TSegment(this.start, this.end, this.text, this.words, {this.speaker});

  Map<String, dynamic> toJson() => {
        's': start,
        'e': end,
        'text': text,
        'speaker': speaker,
        'words': words.map((w) => w.toJson()).toList(),
      };
  factory TSegment.fromJson(Map<String, dynamic> j) => TSegment(
        (j['s'] as num).toDouble(),
        (j['e'] as num).toDouble(),
        '${j['text']}',
        ((j['words'] as List?) ?? const [])
            .map((w) => TWord.fromJson(Map<String, dynamic>.from(w as Map)))
            .toList(),
        speaker: j['speaker'] as String?,
      );
}

class Transcript {
  final String text;
  final String language;
  final double duration;
  final List<TSegment> segments;
  const Transcript(this.text, this.language, this.duration, this.segments);

  Map<String, dynamic> toJson() => {
        'text': text,
        'language': language,
        'duration': duration,
        'segments': segments.map((s) => s.toJson()).toList(),
      };

  factory Transcript.fromJson(Map<String, dynamic> j) => Transcript(
        '${j['text']}',
        '${j['language']}',
        (j['duration'] as num).toDouble(),
        ((j['segments'] as List?) ?? const [])
            .map((s) => TSegment.fromJson(Map<String, dynamic>.from(s as Map)))
            .toList(),
      );

  factory Transcript.fromGroq(Map<String, dynamic> json) {
    final List words = (json['words'] as List?) ?? const [];
    final List segs = (json['segments'] as List?) ?? const [];

    final allWords = words
        .map((w) => TWord(
              '${w['word']}'.trim(),
              (w['start'] as num).toDouble(),
              (w['end'] as num).toDouble(),
            ))
        .toList();

    // Assign each word to the segment it falls in.
    final segments = <TSegment>[];
    int wi = 0;
    for (final s in segs) {
      final double st = (s['start'] as num).toDouble();
      final double en = (s['end'] as num).toDouble();
      final inSeg = <TWord>[];
      while (wi < allWords.length && allWords[wi].start < en) {
        if (allWords[wi].start >= st - 0.05) inSeg.add(allWords[wi]);
        wi++;
      }
      segments.add(TSegment(st, en, '${s['text']}'.trim(), inSeg));
    }

    // Fallback: no segments returned, keep everything as one block.
    if (segments.isEmpty && allWords.isNotEmpty) {
      segments.add(TSegment(allWords.first.start, allWords.last.end,
          '${json['text'] ?? ''}'.trim(), allWords));
    }

    return Transcript(
      '${json['text'] ?? ''}'.trim(),
      '${json['language'] ?? ''}',
      (json['duration'] as num?)?.toDouble() ?? 0,
      segments,
    );
  }
}