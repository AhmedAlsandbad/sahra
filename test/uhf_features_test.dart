import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/opensubtitles.dart';
import 'package:sahra/data/trakt.dart';

void main() {
  test('manage content: category order and renames persist per playlist DB', () {
    final db = Db.open(':memory:');
    for (final (i, id) in ['a', 'b', 'c'].indexed) {
      db.raw.execute('INSERT INTO categories(kind, id, name, sort) VALUES(?, ?, ?, ?)', ['live', id, 'AR | Cat $id', i]);
      db.raw.execute('INSERT INTO items(kind, id, name, category_id) VALUES(?, ?, ?, ?)', ['live', i, 'Ch $i', id]);
    }
    final repo = CatalogRepo(db);
    expect(repo.categories(MediaKind.live).map((c) => c.id), ['a', 'b', 'c']);
    repo.setCategoryOrder(MediaKind.live, ['c', 'a']);
    expect(repo.categories(MediaKind.live).map((c) => c.id), ['c', 'a', 'b']);
    repo.renameCategory(MediaKind.live, 'b', 'رياضة');
    expect(repo.categories(MediaKind.live).firstWhere((c) => c.id == 'b').title, 'رياضة');
    repo.renameCategory(MediaKind.live, 'b', '');
    expect(repo.categories(MediaKind.live).firstWhere((c) => c.id == 'b').title, 'Cat b');
    expect(repo.categories(MediaKind.movie), isEmpty);
    db.raw.dispose();
  });

  test('finds library titles for external references (TMDB id, then title + year)', () {
    final db = Db.open(':memory:');
    void add(int id, String name, String? year, String? tmdb, int q) => db.raw.execute(
        'INSERT INTO items(kind, id, name, year, tmdb, dkey, q) VALUES(?, ?, ?, ?, ?, ?, ?)',
        ['movie', id, name, year, tmdb, dedupeKeyOf(name, year), q]);
    add(1, 'Dune: Part Two (2024) HD', '2024', null, 2);
    add(2, 'Dune: Part Two (2024) 4K', '2024', null, 4);
    add(3, 'Oppenheimer', '2023', '872585', 2);
    final repo = CatalogRepo(db);
    expect(repo.findByRef(MediaKind.movie, tmdb: '872585', title: 'x')?.id, 3);
    expect(repo.findByRef(MediaKind.movie, title: 'Dune: Part Two', year: '2024')?.id, 2);
    expect(repo.findByRef(MediaKind.movie, title: 'Dune: Part Two')?.id, 2);
    expect(repo.findByRef(MediaKind.movie, title: 'Nope', year: '1999'), isNull);
    db.raw.dispose();
  });

  test('parses a Trakt watchlist', () {
    final body = jsonEncode([
      {'listed_at': '2026-01-02T00:00:00.000Z', 'movie': {'title': 'Dune', 'year': 2021, 'ids': {'tmdb': 438631}}},
      {'listed_at': '2026-01-01T00:00:00.000Z', 'show': {'title': 'x'}},
    ]);
    final list = TraktService.parseWatchlist(body, 'movie');
    expect(list.single['title'], 'Dune');
    expect(list.single['year'], '2021');
    expect(list.single['tmdb'], '438631');
  });

  test('OpenSubtitles: query parameters and Arabic-first ordering', () async {
    late Uri seen;
    final client = MockClient((req) async {
      seen = req.url;
      expect(req.headers['Api-Key'], 'k');
      return http.Response(
          jsonEncode({
            'data': [
              {'attributes': {'language': 'en', 'release': 'Movie.EN.1080p', 'download_count': 900, 'files': [{'file_id': 1}]}},
              {'attributes': {'language': 'ar', 'release': 'Movie.AR', 'download_count': 10, 'files': [{'file_id': 2}]}},
              {'attributes': {'language': 'ar', 'release': 'Movie.AR.2', 'download_count': 50, 'files': [{'file_id': 3}]}},
              {'attributes': {'language': 'fr', 'files': []}},
            ]
          }),
          200);
    });
    final api = OpenSubtitles('k', client);
    final r = await api.search(tmdbId: '27205', query: 'Inception');
    expect(seen.queryParameters['tmdb_id'], '27205');
    expect(seen.queryParameters['languages'], 'ar,en');
    expect(r.map((e) => e.fileId), [3, 2, 1]);

    await api.search(tmdbId: '1399', query: 'GoT', season: 1, episode: 2);
    expect(seen.queryParameters['parent_tmdb_id'], '1399');
    expect(seen.queryParameters['season_number'], '1');

    await api.search(query: 'الفيل الأزرق', year: '2019');
    expect(seen.queryParameters['query'], 'الفيل الأزرق');
    expect(seen.queryParameters['year'], '2019');
  });
}
