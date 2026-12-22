import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new_audio/return_code.dart';

import 'transcription_service.dart';

/// Splits large audio/video into small 16 kHz mono FLAC chunks, transcribes
/// them one by one and joins the results.
///
/// - Video tracks are dropped on the phone; only audio is uploaded.
/// - A 606 s chunk is at most ~19 MB (uncompressed size), so it always fits
///   under the 25 MB request limit.
/// - Neighbouring chunks overlap so words on a boundary are not cut. Each word
///   is kept by exactly one chunk, chosen by the word's midpoint.
/// - Every finished chunk is saved in [workDir], so a retry, pause or app
///   restart continues where it stopped.
class MediaSegmenter {
  MediaSegmenter(this._service);

  final TranscriptionService _service;

  static const int _step = 600; // seconds of audio each chunk "owns"
  static const int _pad = 3; // overlap on each side
  static const int _maxWaits = 3; // rate-limit retries per chunk
  static const Duration _maxWait = Duration(minutes: 2);

  /// Real length of the media in seconds.
  Future<double> probeDuration(String path) async {
    final session = await FFprobeKit.getMediaInformation(path);
    final d = double.tryParse(
        session.getMediaInformation()?.getDuration() ?? '');
    if (d == null || d <= 0) {
      throw const TranscriptionException(
          'Could not read this file. It may be damaged.');
    }
    return d;
  }

  int _count(double duration) => math.max(1, ((duration - _pad) / _step).ceil());

  double _from(int i) => i == 0 ? 0 : (i * _step - _pad).toDouble();

  double _to(int i, double duration) =>
      math.min(duration, ((i + 1) * _step + _pad).toDouble());

  File _part(Directory dir, int i) => File('${dir.path}/part_$i.json');

  Future<Transcript?> _readPart(Directory dir, int i) async {
    try {
      final f = _part(dir, i);
      if (!await f.exists()) return null;
      return Transcript.fromJson(
          Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
    } catch (_) {
      return null; // damaged: transcribe this chunk again
    }
  }

  /// Seconds of audio that still have to be sent (used to reserve usage).
  Future<double> remainingSeconds(Directory workDir, double duration) async {
    double total = 0;
    for (int i = 0; i < _count(duration); i++) {
      if (await _readPart(workDir, i) == null) {
        total += math.min(duration, ((i + 1) * _step).toDouble()) - i * _step;
      }
    }
    return total;
  }

  /// [onChunkDone] gets the seconds (without overlap) of each chunk that was
  /// really sent in this run.
  Future<Transcript> transcribe(
    File file, {
    required Directory workDir,
    required double duration,
    CancelToken? cancelToken,
    void Function(double progress)? onUploadProgress,
    void Function(double seconds)? onChunkDone,
  }) async {
    await workDir.create(recursive: true);
    final int n = _count(duration);
    final parts = <Transcript>[];

    for (int i = 0; i < n; i++) {
      _checkCancelled(cancelToken);
      Transcript? part = await _readPart(workDir, i);
      if (part == null) {
        final chunk = File('${workDir.path}/chunk_$i.flac');
        try {
          await _cut(file.path, chunk.path, _from(i), _to(i, duration) - _from(i));
          _checkCancelled(cancelToken);
          part = await _send(chunk, cancelToken,
              (p) => onUploadProgress?.call((i + p) / n));
          await _part(workDir, i).writeAsString(jsonEncode(part.toJson()));
          onChunkDone?.call(
              math.min(duration, ((i + 1) * _step).toDouble()) - i * _step);
        } finally {
          if (await chunk.exists()) await chunk.delete();
        }
      }
      parts.add(part);
      onUploadProgress?.call((i + 1) / n);
    }
    return _merge(parts, duration);
  }

  void _checkCancelled(CancelToken? token) {
    if (token?.isCancelled ?? false) {
      throw const TranscriptionException('Cancelled.');
    }
  }

  Future<void> _cut(
      String input, String output, double start, double length) async {
    // An argument list (not one string) keeps paths with spaces safe.
    final session = await FFmpegKit.executeWithArguments([
      '-y',
      '-ss', start.toStringAsFixed(3),
      '-i', input,
      '-t', length.toStringAsFixed(3),
      '-map', '0:a:0', // first audio track only
      '-vn',
      '-ac', '1',
      '-ar', '16000',
      '-sample_fmt', 's16',
      '-c:a', 'flac',
      output,
    ]);
    if (!ReturnCode.isSuccess(await session.getReturnCode())) {
      throw const TranscriptionException(
          'Could not extract the audio. Check that the file has a sound track.');
    }
  }

  /// Sends one chunk, waiting out short rate limits.
  Future<Transcript> _send(File chunk, CancelToken? token,
      void Function(double) onProgress) async {
    for (int attempt = 0;; attempt++) {
      try {
        return await _service.transcribe(chunk,
            cancelToken: token, onUploadProgress: onProgress);
      } on TranscriptionException catch (e) {
        final wait = e.retryAfter;
        if (wait == null || wait > _maxWait || attempt >= _maxWaits) rethrow;
        await Future.any<void>([
          Future<void>.delayed(wait),
          if (token != null) token.whenCancel.then((_) {}),
        ]);
        _checkCancelled(token);
      }
    }
  }

  /// Shifts each chunk's timestamps to its place in the file and drops the
  /// duplicated overlap.
  Transcript _merge(List<Transcript> parts, double duration) {
    final segments = <TSegment>[];

    for (int i = 0; i < parts.length; i++) {
      final double offset = _from(i);
      final double lo = (i * _step).toDouble();
      final double hi = i == parts.length - 1
          ? double.infinity
          : ((i + 1) * _step).toDouble();

      bool owns(double start, double end) {
        final mid = offset + (start + end) / 2;
        return (i == 0 || mid >= lo) && mid < hi;
      }

      for (final s in parts[i].segments) {
        if (s.words.isEmpty) {
          if (owns(s.start, s.end)) {
            segments.add(
                TSegment(s.start + offset, s.end + offset, s.text, const []));
          }
          continue;
        }
        final kept = s.words.where((w) => owns(w.start, w.end)).toList();
        if (kept.isEmpty) continue;
        final words = kept
            .map((w) => TWord(w.text, w.start + offset, w.end + offset))
            .toList();
        final bool whole = kept.length == s.words.length;
        segments.add(TSegment(
          whole ? s.start + offset : words.first.start,
          whole ? s.end + offset : words.last.end,
          whole ? s.text : words.map((w) => w.text).join(' '),
          words,
        ));
      }
    }

    return Transcript(
      segments.map((s) => s.text).join(' ').trim(),
      parts.first.language,
      duration,
      segments,
    );
  }
}