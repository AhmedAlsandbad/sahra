import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/trakt.dart';

void main() {
  test('imports only exact TMDB matches and respects show reset', () async {
    final db = Db.open(':memory:');
    db.setKv('trakt_client_id', 'test');
    db.setKv('trakt_access', 'test-token');
    db.setKv('trakt_expires', '${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 604800}');
    final client = MockClient((request) async {
      if (request.url.path.endsWith('/movies')) {
        return http.Response(jsonEncode([
          {'movie': {'ids': {'tmdb': 123}}}
        ]), 200);
      }
      return http.Response(jsonEncode([
        {'show': {'ids': {'tmdb': 456}}, 'reset_at': '2025-01-01T00:00:00Z',
         'seasons': [
           {'number': 1, 'episodes': [
             {'number': 1, 'last_watched_at': '2024-01-01T00:00:00Z'},
             {'number': 2, 'last_watched_at': '2025-02-01T00:00:00Z'}
           ]}
         ]}
      ]), 200);
    });
    final trakt = TraktService(db, client);
    expect(await trakt.refreshWatched(force: true), isTrue);
    expect(trakt.movieWatched('123'), isTrue);
    expect(trakt.movieWatched('999'), isFalse);
    expect(trakt.watchedEpisodes('456'), {'1:2'});
    expect(trakt.watchedEpisodes('999'), isEmpty);
    trakt.disconnect();
    expect(trakt.watchedEpisodes('456'), isEmpty);
    db.raw.dispose();
  });
}
