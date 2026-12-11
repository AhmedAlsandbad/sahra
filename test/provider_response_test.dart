import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/xtream_api.dart';

void main() {
  const account = Account(server: 'https://example.test', username: 'test', password: 'test');
  XtreamApi withBody(String body) => XtreamApi(account, MockClient((_) async => http.Response(body, 200)));

  test('classifies provider errors without using their sensitive messages', () {
    expect(classifySeriesLoadFailure(TimeoutException('timeout')), SeriesLoadFailure.timeout);
    expect(classifySeriesLoadFailure(const SocketException('network')), SeriesLoadFailure.network);
    expect(classifySeriesLoadFailure(http.ClientException('network')), SeriesLoadFailure.network);
    expect(classifySeriesLoadFailure(const FormatException()), SeriesLoadFailure.invalidResponse);
    expect(classifySeriesLoadFailure(XtreamException('HTTP 403')), SeriesLoadFailure.server);
    expect(classifySeriesLoadFailure(XtreamException('Invalid series response from provider')),
        SeriesLoadFailure.invalidResponse);
    expect(classifySeriesLoadFailure(StateError('other')), SeriesLoadFailure.unknown);
  });

  test('rejects error responses rather than treating them as a catalog', () async {
    expect(() => withBody('{"error":"denied"}').list('get_live_streams'), throwsA(isA<XtreamException>()));
    expect(() => withBody('null').list('get_live_streams'), throwsA(isA<XtreamException>()));
  });
  test('rejects malformed series responses and accepts an explicit empty list', () async {
    expect(() => withBody('{"error":"denied"}').seriesInfo(1), throwsA(isA<XtreamException>()));
    expect(() => withBody('null').seriesInfo(1), throwsA(isA<XtreamException>()));
    expect((await withBody('{"episodes":[]}').seriesInfo(1))['episodes'], isEmpty);
  });
  test('accepts JSON-encoded episode containers and rejects invalid ones', () async {
    final body = jsonEncode({'episodes': jsonEncode({'1': [{'id': '101'}]})});
    final result = await withBody(body).seriesInfo(1);
    expect(parseEpisodes(result).single.id, 101);
    expect(() => withBody(jsonEncode({'episodes': '{bad'})).seriesInfo(1),
        throwsA(isA<XtreamException>()));
  });
  test('shortEpg caches per channel for the TTL and force refetches', () async {
    var calls = 0;
    final api = XtreamApi(account, MockClient((_) async {
      calls++;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return http.Response(jsonEncode({'epg_listings': [
        {'title': base64Encode(utf8.encode('News')), 'description': '',
         'start_timestamp': now - 60, 'stop_timestamp': now + 3600},
      ]}), 200);
    }));
    expect((await api.shortEpg(7)).single.title, 'News');
    expect((await api.shortEpg(7)).single.title, 'News');
    expect(calls, 1, reason: 'zap back within TTL must not refetch');
    await api.shortEpg(8);
    expect(calls, 2, reason: 'different channel fetches');
    await api.shortEpg(7, force: true);
    expect(calls, 3, reason: 'periodic refresh forces');
  });
  test('accepts list and indexed-object catalogs, including an empty list', () async {
    expect(await withBody('[]').list('get_live_streams'), isEmpty);
    expect(await withBody('{"1":{"name":"Channel"}}').list('get_live_streams'), hasLength(1));
  });
}
