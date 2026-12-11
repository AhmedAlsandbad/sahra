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
}
