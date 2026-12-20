import 'dart:async';

import 'package:flutter/material.dart';

import 'package:verbal/Services/transcription_queue.dart';
import 'package:verbal/Services/usage_limiter.dart';

/// Shows the user's limits: 10 saved recordings and ~40 minutes of audio a day.
///
/// - Upload slots do NOT reset by time. A slot is used by every finished
///   transcript and freed when the user deletes that recording.
/// - Audio time resets every day at midnight UTC.
///
/// - Home page: `const DailyLimitCard()` always shows how many upload slots
///   and minutes are left.
/// - Queue page: `const DailyLimitCard(banner: true)` shows nothing until the
///   user is close to a limit, then a warning, then a "limit reached" message
///   that says how to get going again (delete a recording, or wait for the
///   audio reset).
///
/// It reloads itself:
/// - whenever [UsageLimiter.changes] fires (right after the stored usage has
///   been written), and
/// - when a job is added, finishes, fails or is removed (a short fallback, in
///   case the change does not touch the limiter).
/// It hides itself when the user is signed out or offline.
class DailyLimitCard extends StatefulWidget {
  final bool banner;
  const DailyLimitCard({super.key, this.banner = false});

  @override
  State<DailyLimitCard> createState() => _DailyLimitCardState();
}

class _DailyLimitCardState extends State<DailyLimitCard> {
  static const Color _card = Color(0xFF292C25);
  static const Color _accent = Color(0xFFA7B77A);
  static const Color _text = Color(0xFFF1EFE5);
  static const Color _textSecondary = Color(0xFFA6A79D);
  static const Color _muted = Color(0xFF92968A);
  static const Color _divider = Color(0xFF383B33);
  static const Color _error = Color(0xFFE0907A);
  static const Color _sand = Color(0xFFD6BE8C);

  UsageSnapshot? _usage;
  String _key = '';
  Timer? _later;

  @override
  void initState() {
    super.initState();
    JobQueue.instance.addListener(_onQueue);
    UsageLimiter.instance.changes.addListener(_onUsageChanged);
    _load();
  }

  @override
  void dispose() {
    JobQueue.instance.removeListener(_onQueue);
    UsageLimiter.instance.changes.removeListener(_onUsageChanged);
    _later?.cancel();
    super.dispose();
  }

  /// The limiter just finished writing: read the new values right away.
  void _onUsageChanged() {
    _later?.cancel();
    _load();
  }

  /// Fallback for queue changes that do not go through the limiter.
  void _onQueue() {
    final q = JobQueue.instance;
    final key = '${q.jobs.length}-${q.jobs.map((j) => j.status.index).join()}';
    if (key == _key) return; // progress ticks do not matter here
    _key = key;
    _later?.cancel();
    _later = Timer(const Duration(milliseconds: 1200), _load);
  }

  Future<void> _load() async {
    try {
      final u = await UsageLimiter.instance.snapshot();
      if (mounted) setState(() => _usage = u);
    } catch (_) {
      // Signed out or offline: keep showing what we have (or stay hidden).
    }
  }

  /// When the audio minutes reset (midnight UTC), in the phone's local time.
  String _resetTime() {
    final n = DateTime.now().toUtc();
    final next =
        DateTime.utc(n.year, n.month, n.day).add(const Duration(days: 1)).toLocal();
    final int h12 = next.hour % 12 == 0 ? 12 : next.hour % 12;
    final String mm = next.minute.toString().padLeft(2, '0');
    return '$h12:$mm ${next.hour < 12 ? 'AM' : 'PM'}';
  }

  @override
  Widget build(BuildContext context) {
    final u = _usage;
    if (u == null) return const SizedBox.shrink();

    final int max = UsageLimiter.maxUploads;
    final int left = u.uploadsLeft;
    final int minLeft = (u.remainingSeconds / 60).floor();
    final int minMax = (u.limitSeconds / 60).floor();
    final bool uploadsOut = left == 0;
    final bool minutesOut = u.remainingSeconds < 10;
    final bool reached = uploadsOut || minutesOut;

    if (widget.banner) {
      if (!reached && left > 2) return const SizedBox.shrink();

      final String title;
      final String message;
      if (uploadsOut && minutesOut) {
        title = 'Limits reached';
        message = 'All $max upload slots are used and today\'s $minMax minutes '
            'of audio are gone. Delete a recording to free a slot. Audio '
            'minutes reset at ${_resetTime()}.';
      } else if (uploadsOut) {
        title = 'Upload limit reached';
        message = 'You can keep $max recordings. Delete one to free a slot '
            'before adding more files.';
      } else if (minutesOut) {
        title = 'Daily audio limit reached';
        message = 'You have used today\'s $minMax minutes of audio. Files you '
            'add now will not be transcribed until the limit resets at ${_resetTime()}.';
      } else {
        title = 'Almost at your upload limit';
        message = '$left of $max upload slots left. Delete a recording to free '
            'a slot when you run out.';
      }

      final Color c = reached ? _error : _sand;
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: c),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(reached ? Icons.block : Icons.info_outline,
                  size: 20, color: c),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        style: TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 14, color: c)),
                    const SizedBox(height: 3),
                    Text(message,
                        style: const TextStyle(
                            fontSize: 12.5, height: 1.35, color: _textSecondary)),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget meter(String label, String value, double used) => Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: const TextStyle(fontSize: 11, color: _muted)),
              const SizedBox(height: 3),
              Text(value,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600, color: _text)),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                  value: used.clamp(0.0, 1.0),
                  minHeight: 5,
                  backgroundColor: _divider,
                  valueColor: AlwaysStoppedAnimation<Color>(
                      used >= 1 ? _error : (used > 0.8 ? _sand : _accent)),
                ),
              ),
            ],
          ),
        );

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: reached ? _error : _divider),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(reached ? Icons.block : Icons.speed_outlined,
                    size: 16, color: reached ? _error : _textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    reached ? 'Limit reached' : 'Your limits',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: reached ? _error : _textSecondary),
                  ),
                ),
                // Only the audio minutes reset, so the time is tied to them.
                Text('Audio resets ${_resetTime()}',
                    style: const TextStyle(fontSize: 11, color: _muted)),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                meter('Upload slots left', '$left of $max', u.usedUploads / max),
                const SizedBox(width: 18),
                meter('Audio left today', '$minLeft of $minMax min', u.fractionUsed),
              ],
            ),
            if (uploadsOut) ...[
              const SizedBox(height: 10),
              const Text('Delete a recording to free an upload slot.',
                  style: TextStyle(fontSize: 11.5, color: _muted)),
            ],
          ],
        ),
      ),
    );
  }
}