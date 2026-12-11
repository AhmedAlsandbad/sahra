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
    var duplicateShow = false;
    final client = MockClient((request) async {
      if (broken) return http.Response('{}', 200);
      if (request.url.path.endsWith('/movies')) {
        return http.Response(jsonEncode([
          {'movie': {'ids': {'tmdb': movieId}}}
        ]), 200);
      }
      return http.Response(jsonEncode([
        {'show': {'title': 'حالة خاصة', 'year': 2024, 'ids': {'tmdb': 456}}, 'reset_at': '2025-01-01T00:00:00Z',
         'seasons': [
           {'number': 1, 'episodes': [
             {'number': 1, 'last_watched_at': '2024-01-01T00:00:00Z'},
             {'number': 2, 'last_watched_at': '2025-02-01T00:00:00Z'}
           ]}
         ]},
        if (duplicateShow)
          {'show': {'title': 'حالة خاصة', 'year': 2024, 'ids': {'tmdb': 999}}, 'seasons': []}
      ]), 200, headers: {'content-type': 'application/json; charset=utf-8'});
    });
    final trakt = TraktService(db, client);
    expect(await trakt.refreshWatched(force: true), isTrue);
    expect(trakt.movieWatched('123'), isTrue);
    expect(trakt.movieWatched('999'), isFalse);
    expect(trakt.watchedEpisodes('456'), {'1:2'});
    expect(trakt.watchedEpisodes('999'), isEmpty);
    expect(trakt.watchedShowTmdbByTitle('حاله خاصه', '2024'), '456');
    expect(trakt.watchedShowTmdbByTitle('حالة خاصة', null), isNull);
    expect(trakt.watchedShowTmdbByTitle('حالة خاصة', '2023'), isNull);
    expect(trakt.watchedShowTmdbByTitle('حالة مختلفة', '2024'), isNull);
    duplicateShow = true;
    movieId = 789;
    expect(await trakt.refreshWatched(force: true), isTrue);
    expect(trakt.movieWatched('123'), isFalse);
    expect(trakt.movieWatched('789'), isTrue);
    expect(trakt.watchedShowTmdbByTitle('حالة خاصة', '2024'), isNull);
    broken = true;
    expect(await trakt.refreshWatched(force: true), isFalse);
    expect(trakt.watchedEpisodes('456'), {'1:2'});
    trakt.disconnect();
    expect(trakt.movieWatched('789'), isFalse);
    expect(trakt.watchedEpisodes('456'), isEmpty);
    db.raw.dispose();
  });

  test('watchlist refresh dedupes in flight and gates for 30 minutes', () async {
    final db = Db.open(':memory:');
    db.setKv('trakt_client_id', 'test');
    db.setKv('trakt_access', 'test-token');
    db.setKv('trakt_expires', '${DateTime.now().millisecondsSinceEpoch ~/ 1000 + 604800}');
    var requests = 0;
    final client = MockClient((request) async {
      requests++;
      if (request.url.path.endsWith('/movies')) {
        return http.Response(jsonEncode([
          {'listed_at': '2026-01-01T00:00:00Z', 'movie': {'title': 'Film', 'year': 2024, 'ids': {'tmdb': 123}}}
        ]), 200);
      }
      return http.Response('[]', 200);
    });
    final trakt = TraktService(db, client);
    // Two concurrent callers (activation + home) share one movies+shows fetch.
    final both = await Future.wait([trakt.refreshWatchlist(), trakt.refreshWatchlist()]);
    expect(both, [true, true]);
    expect(requests, 2);
    expect(trakt.cachedWatchlist().single['tmdb'], '123');
    // Fresh cache: no new requests until forced or stale.
    expect(await trakt.refreshWatchlist(), isTrue);
    expect(requests, 2);
    expect(await trakt.refreshWatchlist(force: true), isTrue);
    expect(requests, 4);
    db.setKv('trakt_watchlist_at', '${DateTime.now().millisecondsSinceEpoch - const Duration(minutes: 31).inMilliseconds}');
    expect(await trakt.refreshWatchlist(), isTrue);
    expect(requests, 6);
    // Disconnect drops the cached watchlist so a new account never sees it.
    trakt.disconnect();
    expect(trakt.cachedWatchlist(), isEmpty);
    expect(db.getKv('trakt_watchlist_at'), isNull);
    db.raw.dispose();
  });
}
