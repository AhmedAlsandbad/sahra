import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/epg_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/xtream_api.dart';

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
}
