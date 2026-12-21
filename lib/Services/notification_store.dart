import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'transcription_queue.dart';

class NotificationStore extends ChangeNotifier {
  NotificationStore._();
  static final NotificationStore instance = NotificationStore._();

  DateTime _seenAt = DateTime.now();
  final Set<String> _dismissed = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;
  DateTime get seenAt => _seenAt;

  /// When a finished or failed transcript happened.
  static DateTime timeOf(QueueTranscript t) => t.finishedAt ?? t.createdAt;

  /// A retry that fails again is a new notification, so the time is part of
  /// the key.
  static String keyOf(QueueTranscript t) =>
      '${t.id}:${t.status.name}:${timeOf(t).millisecondsSinceEpoch}';

  bool isDismissed(QueueTranscript t) => _dismissed.contains(keyOf(t));

  /// Finished and failed transcripts you have not dismissed, newest first.
  List<QueueTranscript> terminal(TranscriptQueue q) {
    final list = <QueueTranscript>[
      ...q.completed,
      ...q.failed,
    ].where((t) => !isDismissed(t)).toList();
    list.sort((a, b) => timeOf(b).compareTo(timeOf(a)));
    return list;
  }

  int unread(TranscriptQueue q) =>
      terminal(q).where((t) => timeOf(t).isAfter(_seenAt)).length;

  // ---------- storage ----------

  Future<File> _file() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/verbal');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/notifications.json');
  }

  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString()) as Map;
        final seen = (m['seen'] as num?)?.toInt();
        if (seen != null) {
          _seenAt = DateTime.fromMillisecondsSinceEpoch(seen);
        }
        _dismissed.addAll(((m['dismissed'] as List?) ?? []).map((e) => '$e'));
      }
      // First run: what already exists counts as seen.
    } catch (_) {}
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      final f = await _file();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsString(jsonEncode({
        'seen': _seenAt.millisecondsSinceEpoch,
        'dismissed': _dismissed.toList(),
      }));
      await tmp.rename(f.path);
    } catch (_) {
      // Best effort.
    }
  }

  // ---------- actions ----------

  Future<void> markAllRead() async {
    await ensureLoaded();
    _seenAt = DateTime.now();
    notifyListeners();
    await _save();
  }

  Future<void> dismiss(QueueTranscript t) async {
    await ensureLoaded();
    _dismissed.add(keyOf(t));
    notifyListeners();
    await _save();
  }

  Future<void> dismissAll(Iterable<QueueTranscript> transcripts) async {
    await ensureLoaded();
    _dismissed.addAll(transcripts.map(keyOf));
    notifyListeners();
    await _save();
  }

  Future<void> restore(QueueTranscript t) async {
    await ensureLoaded();
    _dismissed.remove(keyOf(t));
    notifyListeners();
    await _save();
  }
}