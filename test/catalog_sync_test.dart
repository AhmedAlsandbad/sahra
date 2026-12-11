import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/catalog_sync.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/xtream_api.dart';

void main() {
  test('all channels are paged in stable order and searchable', () {
    final db = Db.open(':memory:');
    for (var i = 1; i <= 350; i++) {
      final name = i == 231 ? 'القناة المصرية' : 'Channel $i';
      db.raw.execute('INSERT INTO items(kind, id, name, num, norm) VALUES(?, ?, ?, ?, ?)',
          ['live', i, name, i, normalizeForSearch(name)]);
    }
    final repo = CatalogRepo(db);
    expect(repo.liveCount(), 350);
    final first = repo.livePage(limit: 160);
    final second = repo.livePage(limit: 160, after: first.last);
    final third = repo.livePage(limit: 160, after: second.last);
    expect([first.length, second.length, third.length], [160, 160, 30]);
    expect({...first.map((e) => e.id), ...second.map((e) => e.id), ...third.map((e) => e.id)}.length, 350);
    expect(repo.liveCount(filter: 'القناه المصريه'), 1);
    expect(repo.livePage(filter: 'القناه المصريه').single.id, 231);
    db.raw.dispose();
  });

  test('refresh preserves existing catalog on an empty section and keeps missing artwork', () async {
    final directory = await Directory.systemTemp.createTemp('sahra-catalog-test-');
    final dbPath = '${directory.path}/test.db';
    try {
      var db = Db.open(dbPath);
      db.raw.execute("INSERT INTO items(kind, id, name, icon) VALUES('live', 1, 'Channel', 'old-live')");
      db.raw.execute("INSERT INTO items(kind, id, name, icon) VALUES('movie', 2, 'Movie', 'old-movie')");
      db.raw.execute("INSERT INTO items(kind, id, name, icon) VALUES('series', 3, 'Series', 'old-series')");
      db.raw.dispose();
      const account = Account(server: 'https://example.test', username: 'test', password: 'test');
      var emptyMovie = true;
      final client = MockClient((request) async {
        final action = request.url.queryParameters['action'];
        final data = switch (action) {
          'get_live_streams' => [{'stream_id': 1, 'name': 'Channel'}],
          'get_vod_streams' => emptyMovie ? [] : [{'stream_id': 2, 'name': 'Movie'}],
          'get_series' => [{'series_id': 3, 'name': 'Series', 'stream_icon': 'new-series'}],
          _ => [],
        };
        return http.Response(jsonEncode(data), 200);
      });
      final sync = CatalogSync(dbPath, account, api: XtreamApi(account, client));
      await expectLater(sync.run(), throwsA(isA<XtreamException>()));
      db = Db.open(dbPath);
      expect(CatalogRepo(db).item(MediaKind.movie, 2)?.image, 'old-movie');
      db.raw.dispose();
      emptyMovie = false;
      expect(await sync.run(), 3);
      db = Db.open(dbPath);
      final catalog = CatalogRepo(db);
      expect(catalog.item(MediaKind.live, 1)?.image, 'old-live');
      expect(catalog.item(MediaKind.movie, 2)?.image, 'old-movie');
      expect(catalog.item(MediaKind.series, 3)?.image, 'new-series');
      db.raw.dispose();
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('unchanged sections are not rewritten; a changed section rewrites alone', () async {
    final directory = await Directory.systemTemp.createTemp('sahra-catalog-test-');
    final dbPath = '${directory.path}/test.db';
    try {
      const account = Account(server: 'https://example.test', username: 'test', password: 'test');
      var movieName = 'Movie';
      final client = MockClient((request) async {
        final action = request.url.queryParameters['action'];
        final data = switch (action) {
          'get_live_streams' => [{'stream_id': 1, 'name': 'Channel'}],
          'get_vod_streams' => [{'stream_id': 2, 'name': movieName}],
          'get_series' => [{'series_id': 3, 'name': 'Series'}],
          _ => [],
        };
        return http.Response(jsonEncode(data), 200);
      });
      final sync = CatalogSync(dbPath, account, api: XtreamApi(account, client));
      expect(await sync.run(), 3);

      // Markers a rewrite would erase (plot is not in the provider payload).
      var db = Db.open(dbPath);
      db.raw.execute("UPDATE items SET plot = 'marker'");
      final rowids = {
        for (final r in db.raw.select('SELECT kind, rowid FROM items')) r['kind'] as String: r['rowid'],
      };
      db.raw.dispose();

      // Identical payload: no item writes at all.
      expect(await sync.run(), 3);
      db = Db.open(dbPath);
      expect(db.raw.select("SELECT COUNT(*) AS n FROM items WHERE plot = 'marker'").first['n'], 3);
      expect(
        {for (final r in db.raw.select('SELECT kind, rowid FROM items')) r['kind'] as String: r['rowid']},
        rowids,
      );
      db.raw.dispose();

      // Only the movie section changed: it rewrites, live/series stay put.
      movieName = 'Movie 2';
      expect(await sync.run(), 3);
      db = Db.open(dbPath);
      final catalog = CatalogRepo(db);
      expect(catalog.item(MediaKind.movie, 2)?.name, 'Movie 2');
      expect(
        db.raw.select("SELECT kind FROM items WHERE plot = 'marker' ORDER BY kind")
            .map((r) => r['kind'])
            .toList(),
        ['live', 'series'],
      );
      db.raw.dispose();
    } finally {
      await directory.delete(recursive: true);
    }
  });
}
