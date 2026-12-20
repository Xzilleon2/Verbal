import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'transcription_queue.dart';

/// Remembers which notifications you have seen or dismissed.
///
/// The notifications themselves are not stored: they are built from the live
/// [JobQueue] (finished and failed jobs). This store only keeps
///
/// - the time you last opened the Notifications page (anything newer is
///   "unread"), and
/// - the notifications you dismissed.
///
/// Saved in `verbal/notifications.json` next to the queue index.
/// Needs: path_provider.
class NotificationStore extends ChangeNotifier {
  NotificationStore._();
  static final NotificationStore instance = NotificationStore._();

  DateTime _seenAt = DateTime.now();
  final Set<String> _dismissed = {};
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;
  DateTime get seenAt => _seenAt;

  /// When a finished or failed job happened.
  static DateTime timeOf(QueueJob j) => j.finishedAt ?? j.createdAt;

  /// A retry that fails again is a new notification, so the time is part of
  /// the key.
  static String keyOf(QueueJob j) =>
      '${j.id}:${j.status.name}:${timeOf(j).millisecondsSinceEpoch}';

  bool isDismissed(QueueJob j) => _dismissed.contains(keyOf(j));

  /// Finished and failed jobs you have not dismissed, newest first.
  List<QueueJob> terminal(JobQueue q) {
    final list = <QueueJob>[
      ...q.completed,
      ...q.failed,
    ].where((j) => !isDismissed(j)).toList();
    list.sort((a, b) => timeOf(b).compareTo(timeOf(a)));
    return list;
  }

  int unread(JobQueue q) =>
      terminal(q).where((j) => timeOf(j).isAfter(_seenAt)).length;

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

  Future<void> dismiss(QueueJob j) async {
    await ensureLoaded();
    _dismissed.add(keyOf(j));
    notifyListeners();
    await _save();
  }

  Future<void> dismissAll(Iterable<QueueJob> jobs) async {
    await ensureLoaded();
    _dismissed.addAll(jobs.map(keyOf));
    notifyListeners();
    await _save();
  }

  Future<void> restore(QueueJob j) async {
    await ensureLoaded();
    _dismissed.remove(keyOf(j));
    notifyListeners();
    await _save();
  }
}