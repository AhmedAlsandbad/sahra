import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/smart_names.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/tmdb.dart';
import 'package:sahra/data/xtream_api.dart';
import 'package:sahra/state/app_state.dart';
import 'package:sahra/ui/widgets/cards.dart';

MediaItem _ch(int id, String name) => MediaItem(kind: MediaKind.live, id: id, name: name);

Widget _host(Widget child, {String lang = 'en'}) => MaterialApp(
      locale: Locale(lang),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: child),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('liveVariants', () {
    tearDown(() {
      liveVariants.clear();
      SmartNames.enabled = true;
    });

    test('singleton regrouping removes stale variants', () {
      groupChannels([_ch(1, 'MBC 1 HD'), _ch(2, 'MBC 1 4K')]);
      expect(liveVariants[1]!.map((v) => v.id), [2, 1]);
      // Same channel alone (narrower page / other playlist): no stale pair.
      groupChannels([_ch(1, 'MBC 1 HD')]);
      expect(liveVariants.containsKey(1), isFalse);
      expect(liveVariants.containsKey(2), isTrue, reason: 'untouched ids keep theirs');
      // Smart names off: everything is a singleton, so entries clear.
      SmartNames.enabled = false;
      groupChannels([_ch(1, 'MBC 1 HD'), _ch(2, 'MBC 1 4K')]);
      expect(liveVariants, isEmpty);
    });
  });

  group('CatalogRepo.details', () {
    late Directory dir;
    late Db db;
    late CatalogRepo repo;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sahra-polish-');
      db = Db.open('${dir.path}/t.db');
      repo = CatalogRepo(db);
    });
    tearDown(() async {
      db.raw.dispose();
      await dir.delete(recursive: true);
    });

    test('concurrent calls share one fetch', () async {
      var fetches = 0;
      Future<Map<String, dynamic>> fetch() async {
        fetches++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        return {'info': {'name': 'x'}};
      }

      final results = await Future.wait([
        repo.details('vod:1', fetch),
        repo.details('vod:1', fetch),
        repo.details('vod:1', fetch),
      ]);
      expect(fetches, 1);
      expect(results.map((r) => r['info']), everyElement({'name': 'x'}));
    });

    test('fetched_at is stamped at completion, not fetch start', () async {
      final start = DateTime.now().millisecondsSinceEpoch;
      await repo.details('vod:2', () async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        return {'info': <String, dynamic>{}};
      });
      final at = db.raw.select('SELECT fetched_at FROM details WHERE key = ?', ['vod:2']).first['fetched_at'] as int;
      expect(at - start, greaterThanOrEqualTo(50));
    });

    test('confirmed-empty is only trusted for the short negative TTL', () async {
      var fetches = 0;
      Future<Map<String, dynamic>> fetch() async {
        fetches++;
        return fetches == 1 ? {'_none': true} : {'id': 7};
      }

      expect(await repo.details('tmdb:x', fetch, maxAge: const Duration(days: 7)), {'_none': true});
      // Fresh negative: no refetch yet.
      expect(await repo.details('tmdb:x', fetch, maxAge: const Duration(days: 7)), {'_none': true});
      expect(fetches, 1);
      // Age it past the negative TTL (but far inside 7 days): must refetch.
      db.raw.execute('UPDATE details SET fetched_at = fetched_at - ? WHERE key = ?',
          [const Duration(minutes: 20).inMilliseconds, 'tmdb:x']);
      expect(await repo.details('tmdb:x', fetch, maxAge: const Duration(days: 7)), {'id': 7});
      expect(fetches, 2);
    });

    test('a legacy negative entry cached for days expires on the short TTL', () async {
      final old = DateTime.now().millisecondsSinceEpoch - const Duration(hours: 2).inMilliseconds;
      db.raw.execute('INSERT INTO details(key, json, fetched_at) VALUES(?, ?, ?)',
          ['tmdb:old', '{"_none":true}', old]);
      final got = await repo.details('tmdb:old', () async => {'id': 9},
          maxAge: const Duration(days: 30));
      expect(got, {'id': 9});
    });

    test('transient failure caches nothing', () async {
      await expectLater(
        repo.details('vod:3', () async => throw StateError('boom')),
        throwsStateError,
      );
      expect(db.raw.select('SELECT 1 FROM details WHERE key = ?', ['vod:3']), isEmpty);
      expect(await repo.details('vod:3', () async => {'info': 1}), {'info': 1});
    });
  });

  group('TMDB / Xtream transient failures', () {
    late Directory dir;
    late Db db;
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('sahra-polish-net-');
      db = Db.open('${dir.path}/t.db');
      db.setKv('tmdb_key', 'test-key');
    });
    tearDown(() async {
      db.raw.dispose();
      await dir.delete(recursive: true);
    });

    TmdbService tmdbWith(int status, [String body = '{}']) => TmdbService(
          db,
          CatalogRepo(db),
          client: MockClient((_) async => http.Response(body, status)),
        );

    test('TMDB 500 is not negative-cached; 404 is confirmed-empty', () async {
      final failing = tmdbWith(500);
      expect(
        await failing.fetch(type: 'movie', cacheKey: 'movie:1', tmdbId: '42', title: 'X', language: 'en'),
        isNull,
      );
      expect(db.raw.select('SELECT 1 FROM details'), isEmpty,
          reason: 'a transient outage must not be cached for 7 days');

      final missing = tmdbWith(404);
      expect(
        await missing.fetch(type: 'movie', cacheKey: 'movie:1', tmdbId: '42', title: 'X', language: 'en'),
        isNull,
      );
      final rows = db.raw.select('SELECT json FROM details');
      expect(rows.single['json'], contains('_none'));
    });

    test('TMDB empty search is confirmed-empty, search 429 is not', () async {
      final empty = tmdbWith(200, '{"results":[]}');
      expect(
        await empty.fetch(type: 'movie', cacheKey: 'movie:2', title: 'Nope', language: 'en'),
        isNull,
      );
      expect(db.raw.select('SELECT json FROM details').single['json'], contains('_none'));

      final limited = tmdbWith(429);
      expect(
        await limited.fetch(type: 'movie', cacheKey: 'movie:3', title: 'Nope', language: 'en'),
        isNull,
      );
      expect(db.raw.select("SELECT 1 FROM details WHERE key LIKE '%movie:3%'"), isEmpty);
    });

    test('Xtream vodInfo: malformed body throws, empty map is confirmed-empty', () async {
      const account = Account(server: 'http://panel.example', username: 'u', password: 'p');
      final malformed = XtreamApi(account, MockClient((_) async => http.Response('[]', 200)));
      await expectLater(malformed.vodInfo(1), throwsA(isA<XtreamException>()));
      final empty = XtreamApi(account, MockClient((_) async => http.Response('{}', 200)));
      expect(await empty.vodInfo(1), isEmpty);
    });
  });

  group('AppState account mutations', () {
    test('concurrent switch + remove of the same playlist stays consistent', () async {
      final dir = await Directory.systemTemp.createTemp('sahra-polish-app-');
      addTearDown(() async {
        // Windows: SQLite handles may still be closing; retry briefly,
        // then leave the temp dir to the OS rather than fail the test.
        for (var i = 0; i < 10; i++) {
          try {
            await dir.delete(recursive: true);
            return;
          } catch (_) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
      });
      final secrets = MemorySecretStore();
      final store = await AccountStore.open(dir.path, secrets);
      final ids = <String>[];
      for (final name in ['A', 'B', 'C']) {
        final info = await store.add(
          Account(server: 'http://$name.example', username: name.toLowerCase(), password: 'x'),
          name: name,
        );
        ids.add(info.id);
        // Fresh, non-empty catalog so activation never starts a sync.
        final d = Db.open(store.dbPath(info.id));
        d.raw.execute("INSERT INTO items(kind, id, name) VALUES('live', 1, 'MBC 1 HD')");
        d.setKv('synced_at', '${DateTime.now().millisecondsSinceEpoch}');
        d.raw.dispose();
      }
      store.activeId = ids[0];
      store.global.raw.dispose();

      final app = AppState.instance;
      await app.initWith(dir.path, secrets);
      expect(app.activeAccount?.id, ids[0]);

      // Stale variants from playlist A must not survive the switch.
      groupChannels([_ch(1, 'MBC 1 HD'), _ch(2, 'MBC 1 4K')]);
      expect(liveVariants, isNotEmpty);

      // Switch to B and remove B without awaiting in between: serialized,
      // so the switch lands first and the removal then moves off B.
      final switching = app.switchAccount(ids[1]);
      final removing = app.removeAccount(ids[1]);
      await Future.wait([switching, removing]);

      expect(app.accounts.byId(ids[1]), isNull, reason: 'B is gone');
      expect(app.activeAccount, isNotNull);
      expect(app.activeAccount!.id, isNot(ids[1]));
      expect(app.accounts.byId(app.activeAccount!.id), isNotNull,
          reason: 'active playlist still exists');
      expect(app.db.path, app.accounts.dbPath(app.activeAccount!.id),
          reason: 'bound database matches the active playlist');
      expect(liveVariants, isEmpty, reason: 'variants cleared on deactivate/bind');

      // A failed login must not wedge the queue for later mutations.
      await expectLater(
        app.login(const Account(server: 'http://127.0.0.1:1', username: 'u', password: 'p')),
        throwsA(anything),
      ).timeout(const Duration(seconds: 30));
      await app.switchAccount(ids[2]).timeout(const Duration(seconds: 10));
      expect(app.activeAccount?.id, ids[2]);
    });
  });

  group('semantics', () {
    testWidgets('channel favourite tooltip is state-aware in en and ar', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Widget card(bool fav, String lang) => _host(
            SizedBox(
              width: 200,
              height: 200,
              child: ChannelCard(
                item: _ch(5, 'MBC 1'),
                onTap: () {},
                favorite: fav,
                onFavorite: () {},
              ),
            ),
            lang: lang,
          );
      await tester.pumpWidget(card(false, 'en'));
      expect(find.byTooltip('Add to favourites'), findsOneWidget);
      await tester.pumpWidget(card(true, 'en'));
      expect(find.byTooltip('Remove from favourites'), findsOneWidget);
      await tester.pumpWidget(card(false, 'ar'));
      expect(find.byTooltip('أضف للمفضلة'), findsOneWidget);
      await tester.pumpWidget(card(true, 'ar'));
      expect(find.byTooltip('شيل من المفضلة'), findsOneWidget);
    });

    testWidgets('shelf arrows carry tooltip + semantics label', (tester) async {
      tester.view.physicalSize = const Size(1000, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(ShelfRow(
        title: 'Row',
        count: 5,
        builder: (_, i) => ColoredBox(color: Colors.blue, child: Text('$i')),
      )));
      await tester.pump();
      expect(find.byTooltip('Scroll shelf left'), findsOneWidget);
      expect(find.byTooltip('Scroll shelf right'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Scroll shelf right')), findsWidgets);
      handle.dispose();
    });

    testWidgets('hidden hover overlay is excluded from semantics', (tester) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(_host(SizedBox(
        width: 180,
        height: 300,
        child: PosterCard(
          item: MediaItem(kind: MediaKind.series, id: 77, name: 'Some Show', year: '2024'),
          onTap: () {},
          watched: false,
        ),
      )));
      await tester.pump();
      // Not hovered/focused: the overlay's Play / My List / info actions
      // are invisible and must not be announced.
      expect(find.bySemanticsLabel('Play'), findsNothing);
      expect(find.byTooltip('Play'), findsOneWidget,
          reason: 'tooltip widget exists; only semantics are excluded');
      final semantics = tester.getSemantics(find.byType(PosterCard));
      expect(semantics.toStringDeep(), isNot(contains('Play')));
      handle.dispose();
    });
  });
}
