/// Pure scheduling math for the app's idle timers, so background work wakes
/// at a known deadline instead of polling: programme reminders arm for the
/// next start-minus-lead, and the catalog refresh arms for the moment the
/// catalog goes stale. Kept free of Flutter/AppState so it is unit-testable.

/// A reminder fires this long before the programme starts.
const reminderLead = Duration(minutes: 2);

/// One-shot timers re-arm at most this far out, so a reminder days away
/// (or a system clock change) is re-evaluated instead of trusted blindly.
const maxIdleArm = Duration(hours: 24);

/// How long until the next reminder check is due, or null when no timer is
/// needed at all (no pending reminders). [Duration.zero] means a reminder
/// is already due and should be checked now.
///
/// Reminder entries are the maps stored by Prefs: `start` is epoch
/// milliseconds, `done` marks one that already fired or was retired.
Duration? nextReminderDelay(List<Map<String, dynamic>> reminders, DateTime now) {
  Duration? soonest;
  for (final r in reminders) {
    if (r['done'] == true) continue;
    final rawStart = r['start'];
    final startMs = rawStart is num ? rawStart.toInt() : null;
    if (startMs == null) continue;
    final due = DateTime.fromMillisecondsSinceEpoch(startMs).subtract(reminderLead);
    if (!due.isAfter(now)) return Duration.zero;
    final delay = due.difference(now);
    if (soonest == null || delay < soonest) soonest = delay;
  }
  if (soonest == null) return null;
  return soonest > maxIdleArm ? maxIdleArm : soonest;
}

/// How long until the catalog crosses its staleness deadline. Zero when it
/// is already stale (or was never synced) — the caller still applies its
/// own gates (not playing, no sync already running) and re-arms with a
/// retry delay when a gate blocks the refresh.
Duration catalogRefreshDelay({
  required DateTime? syncedAt,
  required DateTime now,
  required Duration staleAfter,
}) {
  if (syncedAt == null) return Duration.zero;
  final delay = syncedAt.add(staleAfter).difference(now);
  if (delay.isNegative) return Duration.zero;
  return delay > maxIdleArm ? maxIdleArm : delay;
}
