import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/epg_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/xtream_api.dart';
import 'package:sahra/state/prefs.dart';

void main() {
  test('uses short EPG when full guide is empty and preserves it after a failure', () async {
    final db = Db.open(':memory:');
    const account = Account(server: 'https://example.test', username: 'test', password: 'test');
    var failing = false;
    final now = DateTime.now();
    final start = now.millisecondsSinceEpoch ~/ 1000;
    final client = MockClient((request) async {
      if (failing) throw http.ClientException('offline');
      if (request.url.queryParameters['action'] == 'get_simple_data_table') {
        return http.Response(jsonEncode({'epg_listings': []}), 200);
      }
      return http.Response(jsonEncode({'epg_listings': [
        {'start_timestamp': start, 'stop_timestamp': start + 3600,
         'title': base64Encode(utf8.encode('Current programme'))}
      ]}), 200);
    });
    final epg = EpgRepo(db);
    final api = XtreamApi(account, client);
    await epg.ensure(api, [42], concurrency: 1);
    expect(epg.forChannel(42, now.subtract(const Duration(minutes: 1)),
        now.add(const Duration(hours: 2))).single.title, 'Current programme');
    db.raw.execute('UPDATE epg_fetch SET fetched_at = 0 WHERE stream_id = 42');
    failing = true;
    await epg.ensure(api, [42], concurrency: 1);
    expect(epg.forChannel(42, now.subtract(const Duration(minutes: 1)),
        now.add(const Duration(hours: 2))).single.title, 'Current programme');
    final fetched = db.raw.select('SELECT fetched_at FROM epg_fetch WHERE stream_id = 42').first['fetched_at'] as int;
    final next = fetched + EpgRepo.maxAge.inMilliseconds;
    expect(next - DateTime.now().millisecondsSinceEpoch, inInclusiveRange(240000, 310000));
    db.raw.dispose();
  });

  void seed(Db db, int id, DateTime start, DateTime stop, String title) {
    db.raw.execute(
        'INSERT OR REPLACE INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, NULL, ?)',
        [id, start.millisecondsSinceEpoch, stop.millisecondsSinceEpoch, title, title.toLowerCase()]);
  }

  test('forChannels batches a page in one query, matching per-channel results', () {
    final db = Db.open(':memory:');
    final epg = EpgRepo(db);
    final base = DateTime(2026, 12, 11, 20);
    seed(db, 1, base, base.add(const Duration(hours: 1)), 'One A');
    seed(db, 1, base.add(const Duration(hours: 1)), base.add(const Duration(hours: 2)), 'One B');
    seed(db, 2, base.subtract(const Duration(hours: 1)), base.add(const Duration(minutes: 30)), 'Two A');
    seed(db, 2, base.add(const Duration(hours: 5)), base.add(const Duration(hours: 6)), 'Two Late');
    final from = base, to = base.add(const Duration(hours: 3));
    final batch = epg.forChannels([1, 2, 3], from, to);
    expect(batch.keys, containsAll([1, 2, 3]));
    expect(batch[3], isEmpty);
    for (final id in [1, 2]) {
      expect(batch[id]!.map((p) => p.title), epg.forChannel(id, from, to).map((p) => p.title));
    }
    expect(epg.forChannels(const [], from, to), isEmpty);
    db.raw.dispose();
  });

  test('now/next memo: hit within the minute, invalidated explicitly, never past stop', () {
    final db = Db.open(':memory:');
    final epg = EpgRepo(db);
    // Align inside a minute so both lookups share a bucket.
    final t = DateTime(2026, 12, 11, 20, 15, 10);
    seed(db, 7, t.subtract(const Duration(minutes: 10)), t.add(const Duration(seconds: 20)), 'Ending Soon');
    final first = epg.forChannel(7, t, t.add(const Duration(minutes: 1)));
    expect(first.single.title, 'Ending Soon');
    // Rewrite the row behind the repo's back: same-minute lookup is a memo
    // hit (old title), and past the stop time the programme drops out.
    seed(db, 7, t.subtract(const Duration(minutes: 10)), t.add(const Duration(hours: 1)), 'Replaced');
    expect(epg.forChannel(7, t, t.add(const Duration(minutes: 1))).single.title, 'Ending Soon');
    final afterStop = t.add(const Duration(seconds: 30));
    expect(epg.forChannel(7, afterStop, afterStop.add(const Duration(minutes: 1))), isEmpty);
    // Explicit invalidation (guide does this after a background refresh).
    epg.invalidateCache();
    expect(epg.forChannel(7, t, t.add(const Duration(minutes: 1))).single.title, 'Replaced');
    db.raw.dispose();
  });

  test('forChannels batches a guide page and reminders persist in prefs', () {
    final db = Db.open(':memory:');
    final now = DateTime.now();
    void add(int id, int startMin, String title) {
      db.raw.execute(
        'INSERT INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, NULL, ?)',
        [
          id,
          now.add(Duration(minutes: startMin)).millisecondsSinceEpoch,
          now.add(Duration(minutes: startMin + 60)).millisecondsSinceEpoch,
          title,
          title.toLowerCase(),
        ],
      );
      db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)',
          [id, now.millisecondsSinceEpoch]);
    }

    add(1, 0, 'News');
    add(1, 60, 'Match');
    add(2, 30, 'Film');
    final epg = EpgRepo(db);
    final page = epg.forChannels([1, 2, 3], now, now.add(const Duration(hours: 9)));
    expect(page[1]!.map((p) => p.title), ['News', 'Match']);
    expect(page[2]!.single.title, 'Film');
    expect(page[3], isEmpty);
    expect(epg.lastFetched([1, 2, 3]), isNotNull);
    expect(epg.lastFetched(const []), isNull);

    final prefs = Prefs(db);
    final start = now.add(const Duration(hours: 2));
    prefs.toggleReminder('epg:1:${start.millisecondsSinceEpoch}', 'Match', start, 1, channelTitle: 'Sports');
    expect(prefs.reminderKeys, contains('epg:1:${start.millisecondsSinceEpoch}'));
    expect(prefs.reminders.single['channelTitle'], 'Sports');
    prefs.toggleReminder('epg:1:${start.millisecondsSinceEpoch}', 'Match', start, 1);
    expect(prefs.reminders, isEmpty);
    db.raw.dispose();
  });

  test('store caps EPG to the horizon and truncates long descriptions', () async {
    final db = Db.open(':memory:');
    const account = Account(server: 'https://example.test', username: 'test', password: 'test');
    final now = DateTime.now();
    int ts(Duration d) => now.add(d).millisecondsSinceEpoch ~/ 1000;
    Map<String, Object> listing(String title, Duration start, {String descr = ''}) => {
          'start_timestamp': ts(start),
          'stop_timestamp': ts(start + const Duration(hours: 1)),
          'title': base64Encode(utf8.encode(title)),
          'description': base64Encode(utf8.encode(descr)),
        };
    final client = MockClient((request) async => http.Response(
          jsonEncode({
            'epg_listings': [
              listing('Too old', const Duration(days: -3)),
              listing('Yesterday edge', const Duration(hours: -25)),
              listing('Now', Duration.zero, descr: 'x' * 2000),
              listing('Next week', const Duration(days: 7)),
              listing('Too far', const Duration(days: 10)),
            ]
          }),
          200,
        ));
    final epg = EpgRepo(db);
    await epg.ensure(XtreamApi(account, client), [7], concurrency: 1);
    final stored = epg.forChannel(
        7, now.subtract(const Duration(days: 30)), now.add(const Duration(days: 30)));
    expect(stored.map((p) => p.title), ['Now', 'Next week']);
    expect(stored.first.description!.length, EpgRepo.maxDescriptionChars);
    db.raw.dispose();
  });

  test('prune drops old programmes and stale orphan fetch markers', () {
    final db = Db.open(':memory:');
    final now = DateTime.now();
    void add(int id, Duration start, {Duration fetchedAgo = Duration.zero}) {
      db.raw.execute(
        'INSERT INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, NULL, ?)',
        [
          id,
          now.add(start).millisecondsSinceEpoch,
          now.add(start + const Duration(hours: 1)).millisecondsSinceEpoch,
          'P$id',
          'p$id',
        ],
      );
      db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)',
          [id, now.subtract(fetchedAgo).millisecondsSinceEpoch]);
    }

    add(1, const Duration(days: -3)); // programme past horizon
    add(2, const Duration(hours: 1), fetchedAgo: const Duration(days: 30)); // kept: has rows
    // Orphan fetch markers: one stale (pruned), one recent (kept).
    db.raw.execute('INSERT INTO epg_fetch(stream_id, fetched_at) VALUES(3, ?)',
        [now.subtract(const Duration(days: 30)).millisecondsSinceEpoch]);
    db.raw.execute('INSERT INTO epg_fetch(stream_id, fetched_at) VALUES(4, ?)',
        [now.millisecondsSinceEpoch]);

    EpgRepo(db).prune(at: now);

    final ids = db.raw.select('SELECT stream_id FROM epg').map((r) => r['stream_id']).toList();
    expect(ids, [2]);
    final fetchIds =
        db.raw.select('SELECT stream_id FROM epg_fetch ORDER BY stream_id').map((r) => r['stream_id']).toList();
    // 1 lost its only programme and its marker is recent, so it stays;
    // 3 is a stale orphan and goes; 2 and 4 stay.
    expect(fetchIds, [1, 2, 4]);
    db.raw.dispose();
  });
}
