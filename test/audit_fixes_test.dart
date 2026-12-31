import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/backup.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/catalog_sync.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/data/xtream_api.dart';
import 'package:sahra/state/app_state.dart';

void main() {
  late Directory dir;
  final opened = <Db>[];
  setUp(() => dir = Directory.systemTemp.createTempSync('sahra-audit-'));
  tearDown(() {
    for (final d in opened) {
      try {
        d.raw.dispose();
      } catch (_) {}
    }
    opened.clear();
    dir.deleteSync(recursive: true);
  });
  Db fresh(String name) {
    final d = Db.open('${dir.path}/$name.db');
    opened.add(d);
    return d;
  }

  group('catalog sync', () {
    test('a reply of only broken entries keeps the section, and a repeated id is indexed once', () async {
      final path = '${dir.path}/lib.db';
      final seed = Db.open(path);
      seed.raw.execute("INSERT INTO items(kind, id, name) VALUES('movie', 2, 'Old movie')");
      seed.raw.dispose();
      var movies = <Object?>[
        {'name': 'no id'},
        {'stream_id': 9},
      ];
      final client = MockClient((r) async {
        final data = switch (r.url.queryParameters['action']) {
          'get_live_streams' => [
              {'stream_id': 1, 'name': 'Old name'},
              {'stream_id': 1, 'name': 'New name'},
            ],
          'get_vod_streams' => movies,
          'get_series' => [{'series_id': 3, 'name': 'Show'}],
          _ => [],
        };
        return http.Response(jsonEncode(data), 200);
      });
      const acc = Account(server: 'https://example.test', username: 'u', password: 'p');
      final sync = CatalogSync(path, acc, api: XtreamApi(acc, client));
      await expectLater(sync.run(), throwsA(isA<XtreamException>()));
      var d = Db.open(path);
      expect(CatalogRepo(d).item(MediaKind.movie, 2)?.name, 'Old movie');
      d.raw.dispose();

      movies = [{'stream_id': 2, 'name': 'Movie'}];
      expect(await sync.run(), 3);
      d = Db.open(path);
      final repo = CatalogRepo(d);
      expect(repo.search('old name', kind: MediaKind.live), isEmpty);
      expect(repo.search('new name', kind: MediaKind.live).map((m) => m.id), [1]);
      d.raw.dispose();
    });
  });

  group('backup and restore', () {
    const home = AccountInfo(id: 'a', name: 'Home', server: 'http://panel.example/', username: 'me');

    test('sync hashes never travel in a backup', () {
      expect(backupKeepsKey('sync_hash_v2_movie'), isFalse);
      expect(backupKeepsKey('sync_hash_v3_live'), isFalse);
    });

    test('a bad entry at the end leaves nothing half-applied', () {
      final g = fresh('g'), p = fresh('p');
      g.setKv('theme', 'dark');
      final bad = {
        'format': kBackupFormat,
        'version': kBackupVersion,
        'settings': {'theme': 'midnight'},
        'playlists': [
          {
            'name': 'Home', 'server': home.server, 'username': home.username,
            'favorites': [{'kind': 'movie', 'id': 7, 'added_at': 'soon'}],
            'progress': [
              {'key': 'movie:7', 'kind': 'movie', 'item_id': 7, 'title': 'Dune', 'position_ms': '60000', 'updated_at': 5},
              {'key': 'x', 'kind': 'movie', 'item_id': 'oops', 'title': 'Bad'},
            ],
          },
        ],
      };
      final r = restoreBackup(bad, global: g, saved: [home], open: (_) => p);
      expect(r.restored, ['Home']);
      expect(g.getKv('theme'), 'midnight');
      expect(ProgressRepo(p).get('movie:7')?.positionMs, 60000);
      expect(ProgressRepo(p).get('x'), isNull);
      expect(p.raw.select('SELECT added_at FROM favorites').single['added_at'], 0);
    });

    test('two playlists that differ only in case are not mixed up', () {
      const upper = AccountInfo(id: 'u', name: 'Upper', server: 'http://panel.example', username: 'Ahmed');
      const lower = AccountInfo(id: 'l', name: 'Lower', server: 'HTTP://PANEL.example', username: 'ahmed');
      final g = fresh('g2'), pu = fresh('pu'), pl = fresh('pl');
      final backup = {
        'format': kBackupFormat,
        'version': kBackupVersion,
        'playlists': [
          {'name': 'Lower', 'server': 'http://panel.example', 'username': 'ahmed', 'kv': {'sub_scale': '2'}},
          {'name': 'Other', 'server': 'http://panel.example', 'username': 'AHMED'},
        ],
      };
      final r = restoreBackup(backup, global: g, saved: [upper, lower], open: (a) => a.id == 'u' ? pu : pl);
      expect(r.restored, ['Lower']);
      expect(r.missing, ['Other']);
      expect(pl.getKv('sub_scale'), '2');
      expect(pu.getKv('sub_scale'), isNull);
    });

    test('a new source clears the old library but keeps player settings', () {
      final d = fresh('src');
      d.raw.execute("INSERT INTO items(kind, id, name) VALUES('live', 1, 'Old')");
      d.raw.execute("INSERT INTO favorites(kind, id, added_at) VALUES('live', 1, 0)");
      d.setKv('sync_hash_v3_live', 'abc');
      d.setKv('sub_scale', '1.4');
      clearSourceData(d);
      expect(d.raw.select('SELECT COUNT(*) AS n FROM items').first['n'], 0);
      expect(d.raw.select('SELECT COUNT(*) AS n FROM favorites').first['n'], 0);
      expect(d.getKv('sync_hash_v3_live'), isNull);
      expect(d.getKv('sub_scale'), '1.4');
    });
  });

  group('finished and matching', () {
    test('a two-hour film is not finished with twelve minutes left', () {
      const twoHours = 7200000;
      expect(ProgressRepo.isFinished(twoHours - 12 * 60000, twoHours), isFalse);
      expect(ProgressRepo.isFinished(twoHours - 4 * 60000, twoHours), isTrue);
      expect(ProgressRepo.isFinished(6000000, twoHours, creditsAtMs: 6000000), isTrue);
    });

    test('a title with no year matches only when it means one release', () {
      MediaItem m(int id, String name, {String? year, String? tmdb}) =>
          MediaItem(kind: MediaKind.movie, id: id, name: name, year: year, tmdb: tmdb);
      expect(sameTitle([m(1, 'Dune', year: '1984'), m(2, 'Dune', year: '2021')], kind: MediaKind.movie, title: 'Dune'),
          isNull);
      expect(sameTitle([m(1, 'Dune', year: '1984')], kind: MediaKind.movie, title: 'Dune')?.id, 1);
      expect(
          sameTitle([m(1, 'Dune', tmdb: '841'), m(2, 'Dune', tmdb: '438631')],
                  kind: MediaKind.movie, title: 'Dune', tmdb: '438631')
              ?.id,
          2);
    });

    test('a channel name shared by two countries is not guessed', () {
      MediaItem c(int id, String name) => MediaItem(kind: MediaKind.live, id: id, name: name);
      final hits = [c(1, 'UK | MBC 1'), c(2, 'AR | MBC 1 HD')];
      expect(sameTitle(hits, kind: MediaKind.live, title: 'AR | MBC 1')?.id, 2);
      expect(sameTitle(hits, kind: MediaKind.live, title: 'MBC 1'), isNull);
    });

    test('a typed channel number finds a channel not paged in yet', () {
      final d = fresh('live');
      for (var i = 1; i <= 400; i++) {
        d.raw.execute("INSERT INTO items(kind, id, name, num) VALUES('live', ?, ?, ?)", [i, 'Ch $i', i]);
      }
      expect(CatalogRepo(d).liveByNumber(301)?.id, 301);
      expect(CatalogRepo(d).liveByNumber(999), isNull);
    });
  });
}
