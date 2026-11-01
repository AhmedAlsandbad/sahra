import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/trakt.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/data/models.dart';

void main() {
  test('preserves a newer local rewatch and accepts a newer remote watch', () {
    const local = ProgressEntry(key: 'e:1', kind: 'episode', itemId: 1, title: 'Episode', updatedAt: 2000);
    const watched = ProgressEntry(key: 'e:2', kind: 'episode', itemId: 2, title: 'Episode', watched: true, updatedAt: 1000);
    const queued = ProgressEntry(key: 'e:3', kind: 'episode', itemId: 3, title: 'Episode', queued: true, updatedAt: 3000);
    expect(shouldImportTraktWatch(local, 1000), isFalse);
    expect(shouldImportTraktWatch(local, 3000), isTrue);
    expect(shouldImportTraktWatch(watched, 3000), isFalse);
    expect(shouldImportTraktWatch(queued, 1000), isTrue);
    expect(shouldImportTraktWatch(null, 0), isTrue);
  });

  test('imports only exact TMDB matches and respects show reset', () async {
    final db = Db.open(':memory:');
    db.setKv('trakt_client_id', 'test');
    db.setKv('trakt_access', 'test-token');
    db.setKv('trakt_expires', '${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 604800}');
    var broken = false;
    var movieId = 123;
    final client = MockClient((request) async {
      if (broken) return http.Response('{}', 200);
      if (request.url.path.endsWith('/movies')) {
        return http.Response(jsonEncode([
          {'movie': {'ids': {'tmdb': movieId}}}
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
    movieId = 789;
    expect(await trakt.refreshWatched(force: true), isTrue);
    expect(trakt.movieWatched('123'), isFalse);
    expect(trakt.movieWatched('789'), isTrue);
    broken = true;
    expect(await trakt.refreshWatched(force: true), isFalse);
    expect(trakt.watchedEpisodes('456'), {'1:2'});
    trakt.disconnect();
    expect(trakt.movieWatched('789'), isFalse);
    expect(trakt.watchedEpisodes('456'), isEmpty);
    db.raw.dispose();
  });
}
