import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/state/idle_timers.dart';

void main() {
  final now = DateTime(2026, 1, 1, 20);

  Map<String, dynamic> reminder(DateTime start, {bool done = false}) => {
        'key': 'k${start.millisecondsSinceEpoch}',
        'title': 'Match',
        'start': start.millisecondsSinceEpoch,
        'channel': 1,
        'done': done,
      };

  group('nextReminderDelay', () {
    test('no timer when there are no reminders', () {
      expect(nextReminderDelay(const [], now), isNull);
    });

    test('no timer when every reminder is done or malformed', () {
      final list = [
        reminder(now.add(const Duration(hours: 1)), done: true),
        {'key': 'x', 'done': false},
        {'key': 'y', 'start': 'soon', 'done': false},
      ];
      expect(nextReminderDelay(list, now), isNull);
    });

    test('arms for start minus the two-minute lead', () {
      final list = [reminder(now.add(const Duration(minutes: 32)))];
      expect(nextReminderDelay(list, now), const Duration(minutes: 30));
    });

    test('picks the soonest pending reminder', () {
      final list = [
        reminder(now.add(const Duration(hours: 3))),
        reminder(now.add(const Duration(minutes: 12))),
        reminder(now.add(const Duration(minutes: 5)), done: true),
      ];
      expect(nextReminderDelay(list, now), const Duration(minutes: 10));
    });

    test('due now inside the lead window and after the start', () {
      expect(nextReminderDelay([reminder(now.add(const Duration(minutes: 1)))], now), Duration.zero);
      expect(nextReminderDelay([reminder(now.subtract(const Duration(minutes: 10)))], now), Duration.zero);
    });

    test('re-arming after a fire targets the following reminder', () {
      final first = reminder(now.add(const Duration(minutes: 1)));
      final second = reminder(now.add(const Duration(hours: 2)));
      expect(nextReminderDelay([first, second], now), Duration.zero);
      first['done'] = true;
      expect(nextReminderDelay([first, second], now), const Duration(minutes: 118));
    });

    test('caps a far-future arm at a day', () {
      final list = [reminder(now.add(const Duration(days: 6)))];
      expect(nextReminderDelay(list, now), maxIdleArm);
    });
  });

  group('catalogRefreshDelay', () {
    const staleAfter = Duration(hours: 6);

    test('arms for the staleness deadline', () {
      final syncedAt = now.subtract(const Duration(hours: 2));
      expect(
        catalogRefreshDelay(syncedAt: syncedAt, now: now, staleAfter: staleAfter),
        const Duration(hours: 4),
      );
    });

    test('zero once stale or never synced', () {
      expect(
        catalogRefreshDelay(syncedAt: now.subtract(const Duration(hours: 7)), now: now, staleAfter: staleAfter),
        Duration.zero,
      );
      expect(catalogRefreshDelay(syncedAt: null, now: now, staleAfter: staleAfter), Duration.zero);
    });

    test('a fresh sync pushes the deadline out', () {
      expect(
        catalogRefreshDelay(syncedAt: now, now: now, staleAfter: staleAfter),
        staleAfter,
      );
    });
  });
}
