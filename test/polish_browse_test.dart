// Regression tests for the browse/search/details polish wave:
// card state identity, central My List tick, search generation guard,
// browse sort/filter, details defaults + error states, and hidden
// controls staying out of focus/semantics.

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/core/theme.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/tmdb.dart';
import 'package:sahra/state/app_state.dart';
import 'package:sahra/ui/screens/browse.dart';
import 'package:sahra/ui/screens/details_common.dart';
import 'package:sahra/ui/screens/details_movie.dart';
import 'package:sahra/ui/screens/home.dart';
import 'package:sahra/ui/screens/person.dart';
import 'package:sahra/ui/screens/search.dart';
import 'package:sahra/ui/widgets/cached_image.dart';
import 'package:sahra/ui/widgets/cards.dart';
import 'package:sahra/ui/widgets/item_menu.dart';

void _seedItem(Db db, String kind, int id, String name,
    {String? cat, String? genre, String? backdrop, double rating = 7.5}) {
  final year = extractYear(name);
  db.raw.execute(
    'INSERT INTO items(kind, id, name, icon, category_id, rating, added, ext, year, backdrop, tmdb, plot, genre, num, epg, '
    'title, dkey, q, norm) VALUES(?, ?, ?, NULL, ?, ?, ?, ?, ?, ?, NULL, NULL, ?, NULL, NULL, ?, ?, ?, ?)',
    [
      kind, id, name, cat, rating, 1700000000 + id, kind == 'movie' ? 'mkv' : null,
      year, backdrop, genre, displayTitle(name), dedupeKeyOf(name, year),
      qualityOf(name), normalizeForSearch(name),
    ],
  );
  db.raw.execute('INSERT INTO search(norm, kind, ref) VALUES(?, ?, ?)',
      [normalizeForSearch(name), kind, id]);
}

Widget _host(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      locale: const Locale('en'),
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: child,
    );

MediaItem _item(MediaKind kind, int id) => AppState.instance.catalog.item(kind, id)!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final app = AppState.instance;

  setUpAll(() async {
    final tmp = await Directory.systemTemp.createTemp('sahra-polish-');
    final secrets = MemorySecretStore();
    final store = await AccountStore.open(tmp.path, secrets);
    final home = await store.add(
        const Account(server: 'http://panel.sahra.test:8080', username: 'ahmed', password: 'x'),
        name: 'Home');
    final office = await store.add(
        const Account(server: 'http://office.example.tv', username: 'office', password: 'y'),
        name: 'Office');
    store.activeId = home.id;

    final db = Db.open(store.dbPath(home.id));
    db.raw.execute("INSERT INTO categories(kind, id, name, sort) VALUES('movie', 'm1', 'Movies', 0)");
    db.raw.execute("INSERT INTO categories(kind, id, name, sort) VALUES('series', 's1', 'Series', 0)");
    db.raw.execute("INSERT INTO categories(kind, id, name, sort) VALUES('live', 'l1', 'Live', 0)");
    _seedItem(db, 'movie', 1, 'Alpha (2019) [FHD]', cat: 'm1', genre: 'Action',
        backdrop: 'http://img.sahra.test/alpha-backdrop.png');
    _seedItem(db, 'movie', 2, 'Alpha (2019) [4K]', cat: 'm1', genre: 'Action');
    _seedItem(db, 'movie', 3, 'Beta (2020)', cat: 'm1', genre: 'Drama',
        backdrop: 'http://img.sahra.test/beta-backdrop.png');
    _seedItem(db, 'movie', 4, 'Gamma (2021)', cat: 'm1', genre: 'Comedy',
        backdrop: 'http://img.sahra.test/gamma-backdrop.png');
    _seedItem(db, 'series', 10, 'Delta Show (2022)', cat: 's1', genre: 'Drama');
    _seedItem(db, 'live', 20, 'Channel One', cat: 'l1');
    db.raw.execute("INSERT INTO favorites(kind, id, added_at) VALUES('movie', 1, 1)");
    db.setKv('synced_at', '${DateTime.now().millisecondsSinceEpoch}');
    db.setKv('tmdb_key', 'test-key');
    db.setKv('detail_preview', '0');
    db.setKv('max_connections', '1');
    db.raw.dispose();

    final other = Db.open(store.dbPath(office.id));
    _seedItem(other, 'movie', 50, 'Elsewhere Only (2023)', genre: 'Drama');
    other.raw.dispose();
    store.global.raw.dispose();

    await app.initWith(tmp.path, secrets);
    app.locale = const Locale('en');
  });

  void bigView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  test('toggleMyList bumps the tick centrally, exactly once per toggle', () {
    final before = app.progressTick.value;
    expect(app.toggleMyList(MediaKind.movie, 3), isTrue);
    expect(app.progressTick.value, before + 1);
    // The poster helper must not add a second bump.
    expect(togglePosterMyList(_item(MediaKind.movie, 3)), isFalse);
    expect(app.progressTick.value, before + 2);
  });

  testWidgets('PosterCard drops cached hover state when the item changes', (tester) async {
    bigView(tester);
    Widget card(MediaItem item) => _host(Scaffold(
          body: Center(
            child: SizedBox(width: 170, height: 300, child: PosterCard(item: item, onTap: () {})),
          ),
        ));
    await tester.pumpWidget(card(_item(MediaKind.movie, 1))); // Alpha, in My List
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(tester.getCenter(find.byType(PosterCard)));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.textContaining('Action'), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // Same slot, another title (no key): no stale genre or My List check.
    await tester.pumpWidget(card(_item(MediaKind.movie, 3))); // Beta
    await tester.pump();
    expect(find.textContaining('Action'), findsNothing);
    expect(find.byIcon(Icons.check_rounded), findsNothing);

    // Re-hover loads Beta's own data.
    await mouse.moveTo(const Offset(10, 10));
    await tester.pump(const Duration(milliseconds: 300));
    await mouse.moveTo(tester.getCenter(find.byType(PosterCard)));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.textContaining('Drama'), findsOneWidget);
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    await mouse.removePointer();
  });

  testWidgets('ContinueCard recomputes backdrop when the entry changes', (tester) async {
    bigView(tester);
    ProgressEntry entry(int id, String title) => ProgressEntry(
          key: 'm:$id', kind: 'movie', itemId: id, title: title,
          image: 'http://img.sahra.test/poster-$id.png',
          positionMs: 600000, durationMs: 3600000, updatedAt: 1,
        );
    Widget card(ProgressEntry e) =>
        _host(Scaffold(body: Center(child: ContinueCard(entry: e, onTap: () {}))));
    await tester.pumpWidget(card(entry(3, 'Beta')));
    expect(tester.widget<NetImage>(find.byType(NetImage).first).url,
        'http://img.sahra.test/beta-backdrop.png');
    await tester.pumpWidget(card(entry(4, 'Gamma')));
    await tester.pump();
    expect(tester.widget<NetImage>(find.byType(NetImage).first).url,
        'http://img.sahra.test/gamma-backdrop.png');
  });

  testWidgets('hero My List button refreshes when toggled elsewhere', (tester) async {
    bigView(tester);
    await tester.pumpWidget(_host(Scaffold(body: HeroBanner(item: _item(MediaKind.movie, 3), height: 500))));
    await tester.pump();
    expect(find.text('My List'), findsOneWidget);
    app.toggleMyList(MediaKind.movie, 3);
    await tester.pump();
    expect(find.text('In My List'), findsOneWidget);
    app.toggleMyList(MediaKind.movie, 3); // restore
    await tester.pump();
    expect(find.text('My List'), findsOneWidget);
  });

  testWidgets('hidden shelf arrows and related fav stay out of focus/semantics', (tester) async {
    bigView(tester);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_host(Scaffold(
      body: ShelfRow(
        title: 'Row',
        count: 3,
        builder: (c, i) => PosterCard(
            key: ValueKey('shelf:$i'), item: _item(MediaKind.movie, 3 + i % 2), onTap: () {}),
      ),
    )));
    await tester.pump();
    bool arrowsExcluded() => tester
        .widgetList<ExcludeFocus>(find.byType(ExcludeFocus))
        .where((w) => w.excluding)
        .isNotEmpty;
    expect(arrowsExcluded(), isTrue, reason: 'arrows hidden until hover');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    await mouse.moveTo(tester.getTopLeft(find.byType(ShelfRow)) + const Offset(400, 160));
    await tester.pump(const Duration(milliseconds: 300));
    // Poster overlays are still hidden, but the arrows are now reachable:
    // exactly the two arrow ExcludeFocus wrappers flipped.
    final arrowStates = tester
        .widgetList<ExcludeFocus>(find.descendant(
            of: find.byType(ShelfRow), matching: find.byType(ExcludeFocus)))
        .map((w) => w.excluding)
        .toList();
    expect(arrowStates.where((e) => !e).length, greaterThanOrEqualTo(2));
    await mouse.removePointer();

    // Related cards: Alpha is in My List (fav visible), Beta is not
    // (fav hidden, so absent from semantics until hover/focus).
    await tester.pumpWidget(_host(Scaffold(
      body: MoreLikeThis(items: [_item(MediaKind.movie, 1), _item(MediaKind.movie, 3)]),
    )));
    await tester.pump();
    bool favExcluded(String tooltip) {
      final finder = find.ancestor(
          of: find.byTooltip(tooltip), matching: find.byType(ExcludeSemantics));
      return tester.widget<ExcludeSemantics>(finder.first).excluding;
    }
    expect(favExcluded('In My List'), isFalse, reason: 'visible fav is reachable');
    expect(favExcluded('My List'), isTrue, reason: 'hidden fav is excluded');
    semantics.dispose();
  });

  testWidgets('sticky bar is excluded while hidden, reachable once shown', (tester) async {
    bigView(tester);
    final controller = ScrollController();
    await tester.pumpWidget(_host(DetailScaffold(
      controller: controller,
      stickyTitle: 'Alpha',
      stickyPlayLabel: 'Play',
      onStickyPlay: () {},
      onStickyFav: () {},
      body: CustomScrollView(controller: controller, slivers: const [
        SliverToBoxAdapter(child: SizedBox(height: 3000)),
      ]),
    )));
    await tester.pump();
    bool stickyExcluded() => tester
        .widgetList<ExcludeFocus>(find.byType(ExcludeFocus))
        .any((w) => w.excluding);
    expect(stickyExcluded(), isTrue);
    controller.jumpTo(1500);
    await tester.pump(const Duration(milliseconds: 400));
    expect(stickyExcluded(), isFalse);
  });

  testWidgets('search: showQuery supersedes a pending debounce', (tester) async {
    bigView(tester);
    final key = GlobalKey<SearchScreenState>();
    await tester.pumpWidget(_host(Scaffold(body: SearchScreen(key: key))));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Alpha');
    // Before the 90ms debounce fires, the palette lands with another query.
    key.currentState!.showQuery('Beta');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Beta'), findsWidgets);
    expect(find.text('Alpha'), findsNothing);
  });

  testWidgets('search: catalog change reruns the query; elsewhere label is honest',
      (tester) async {
    bigView(tester);
    await tester.pumpWidget(_host(const Scaffold(body: SearchScreen())));
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'Gamma');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Gamma'), findsWidgets);
    expect(find.text('Gamma Returns'), findsNothing);

    // A sync lands a new matching title: results refresh without retyping.
    _seedItem(app.db, 'movie', 5, 'Gamma Returns (2024)', cat: 'm1', genre: 'Comedy');
    app.catalogTick.value++;
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Gamma Returns'), findsWidgets);

    // Only in the other playlist: say so instead of "No results".
    await tester.enterText(find.byType(TextField).first, 'Elsewhere');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Not in this playlist'), findsOneWidget);
    expect(find.textContaining('No results for'), findsNothing);
    expect(find.text('Elsewhere Only'), findsWidgets);
  });

  testWidgets('browse: sort keeps the in-folder search; empty state can clear it',
      (tester) async {
    bigView(tester);
    await tester.pumpWidget(_host(const Scaffold(body: BrowseScreen(kind: MediaKind.movie))));
    await tester.pump();
    final field = find.widgetWithText(TextField, 'Search this folder…');
    await tester.enterText(field, 'Alpha');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Alpha'), findsWidgets);
    expect(find.text('Beta'), findsNothing);

    // Changing sort must not wipe the search.
    await tester.tap(find.byIcon(Icons.sort_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, 'Alpha');
    expect(find.text('Alpha'), findsWidgets);
    expect(find.text('Beta'), findsNothing);

    // A search with no hits names the query and offers to clear it.
    await tester.enterText(field, 'zzzz');
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('Nothing in this folder matches "zzzz"'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(find.text('Beta'), findsWidgets);
  });

  testWidgets('movie details defaults to the opened copy and offers provider retry',
      (tester) async {
    bigView(tester);
    await tester.pumpWidget(_host(MovieDetailsScreen(item: _item(MediaKind.movie, 1))));
    // Provider fetch fails (mock HTTP 400) with no cached details.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Failed to load'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    // The opened FHD copy is selected, not the best-quality 4K copy.
    final chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).toList();
    expect(chips.length, 2);
    final selected = chips.where((c) => c.selected).toList();
    expect(selected.length, 1);
    final label = (selected.single.label as Column).children.first as Text;
    expect(label.data, contains('FHD'));

    // Retry runs again and lands back on the error state, not a dead page.
    await tester.tap(find.text('Retry'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Failed to load'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3)); // flush preview timer
  });

  testWidgets('person page shows an error with retry when TMDB returns nothing',
      (tester) async {
    bigView(tester);
    await tester.pumpWidget(
        _host(const PersonScreen(member: CastMember('Some Actor', 'Hero', null, 999001))));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Failed to load'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('Failed to load'), findsOneWidget);
  });
}
