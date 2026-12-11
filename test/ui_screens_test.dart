@Tags(['screenshots'])
library;

// Screenshot suite: renders the main screens with realistic Arabic + English
// data (long titles, missing posters, empty states) at desktop and phone
// sizes, in Arabic (RTL) and English (LTR), and saves PNGs under
// build/screenshots/. Any FlutterError while laying out a screen (e.g. a
// RenderFlex overflow) fails that screen's test, so CI catches regressions.
//
// Run: flutter test --tags screenshots test/ui_screens_test.dart

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sahra/app.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/core/theme.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/state/app_state.dart';
import 'package:sahra/ui/screens/details_movie.dart';
import 'package:sahra/ui/screens/details_series.dart';
import 'package:sahra/ui/screens/guide.dart';
import 'package:sahra/ui/screens/login.dart';
import 'package:sahra/ui/screens/manage_content.dart';
import 'package:sahra/data/opensubtitles.dart';
import 'package:sahra/ui/widgets/subtitle_search.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:sahra/ui/widgets/account_switcher.dart';
import 'package:sahra/ui/widgets/reconnect_chip.dart';
import 'package:sahra/ui/widgets/shortcuts_sheet.dart';

const _sizes = <String, Size>{
  '1440x900': Size(1440, 900),
  '1280x720': Size(1280, 720),
  '1024x768': Size(1024, 768),
  'phone-390x844': Size(390, 844),
};

final _outDir = Directory(p.join('build', 'screenshots'));
final _shotKey = GlobalKey();

// ------------------------------------------------------------ fake data

String _img(String kind, int id) => 'http://img.sahra.test/$kind/$id.png';

const _movieCats = [
  ('m1', 'AR | أفلام عربية'),
  ('m2', 'EN | Action & Adventure'),
  ('m3', 'VOD | Kids أطفال'),
  ('m4', 'NETFLIX | A very long category name that should be truncated nicely'),
];
const _seriesCats = [('s1', 'AR | مسلسلات رمضان'), ('s2', 'EN | Drama'), ('s3', 'TR | مسلسلات تركية مدبلجة')];
const _liveCats = [('l1', 'AR | مصر'), ('l2', 'SPORTS | رياضة'), ('l3', 'EN | News')];

const _movies = [
  'AR | الفيل الأزرق 2 (2019) [FHD]',
  'AR | الفيل الأزرق 2 (2019) [4K]',
  'EN - The Lord of the Rings: The Return of the King (Extended Edition) (2003) 4K',
  'Dune: Part Two (2024)',
  'AR | كيرة والجن (2022)',
  'Oppenheimer (2023) FHD',
  'AR | ولاد رزق 3: القاضية (2024)',
  'Inside Out 2 (2024)',
  'AR | الممر (2019)',
  'Spider-Man: Across the Spider-Verse (2023)',
  'AR | بحب السيما (2004)',
  'Interstellar (2014)',
  'AR | تيتو (2004)',
  'Everything Everywhere All at Once (2022)',
  'AR | الإرهاب والكباب (1992)',
  'The Grand Budapest Hotel (2014)',
  'AR | عسل إسود (2010)',
  'Mad Max: Fury Road (2015)',
  'AR | الكنز: الحقيقة والخيال (2017)',
  'Parasite (2019)',
  'AR | هيبتا: المحاضرة الأخيرة (2016)',
  'Top Gun: Maverick (2022)',
  'AR | الجزيرة 2 (2014)',
  'Coco (2017)',
];

const _series = [
  'AR | الحشاشين (2024)',
  'House of the Dragon (2022)',
  'AR | جعفر العمدة (2023)',
  'Breaking Bad (2008)',
  'AR | لعبة نيوتن (2021)',
  'TR | قيامة أرطغرل مدبلج (2014)',
  'The Bear (2022)',
  'AR | الاختيار 3 (2022)',
  'Severance (2022)',
  'AR | ما وراء الطبيعة (2020)',
  'Shōgun (2024)',
  'AR | رسالة الإمام (2023)',
];

const _channels = [
  ('MBC مصر HD', 'l1'),
  ('ON E FHD', 'l1'),
  ('CBC سي بي سي', 'l1'),
  ('الحياة HD', 'l1'),
  ('beIN SPORTS 1 4K', 'l2'),
  ('beIN SPORTS 2 HD', 'l2'),
  ('أون تايم سبورت 1', 'l2'),
  ('SSC Sport 1 FHD', 'l2'),
  ('Al Jazeera English', 'l3'),
  ('BBC World News', 'l3'),
  ('سكاي نيوز عربية', 'l3'),
  ('CNN International with a very long channel name', 'l3'),
  ('AR | beIN SPORTS 1 HD', 'l2'), // same channel as #5 in another quality
];

const _programmes = [
  'نشرة الأخبار',
  'Premier League: Arsenal vs Liverpool',
  'صباح الخير يا مصر',
  'Documentary: Planet Earth III',
  'الدوري المصري: الأهلي × الزمالك',
  'Talk show with a really long programme title that keeps going',
];

void _seed(Db db) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final rnd = Random(7);
  void cat(String kind, String id, String name, int sort) =>
      db.raw.execute('INSERT INTO categories(kind, id, name, sort) VALUES(?, ?, ?, ?)', [kind, id, name, sort]);
  void item(String kind, int id, String name, String? cat,
      {String? icon, double rating = 0, int added = 0, int? num, String? backdrop, String? plot, String? genre}) {
    final year = extractYear(name);
    db.raw.execute(
      'INSERT INTO items(kind, id, name, icon, category_id, rating, added, ext, year, backdrop, tmdb, plot, genre, num, epg, '
      'title, dkey, q, norm) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?, NULL, ?, ?, ?, ?)',
      [kind, id, name, icon, cat, rating, added, kind == 'movie' ? 'mkv' : null, year, backdrop, plot, genre, num,
        displayTitle(name), dedupeKeyOf(name, year), qualityOf(name), normalizeForSearch(name)],
    );
    db.raw.execute('INSERT INTO search(norm, kind, ref) VALUES(?, ?, ?)', [normalizeForSearch(name), kind, id]);
  }

  for (var i = 0; i < _movieCats.length; i++) {
    cat('movie', _movieCats[i].$1, _movieCats[i].$2, i);
  }
  for (var i = 0; i < _seriesCats.length; i++) {
    cat('series', _seriesCats[i].$1, _seriesCats[i].$2, i);
  }
  for (var i = 0; i < _liveCats.length; i++) {
    cat('live', _liveCats[i].$1, _liveCats[i].$2, i);
  }
  for (var i = 0; i < _movies.length; i++) {
    final id = 100 + i;
    item('movie', id, _movies[i], _movieCats[i % _movieCats.length].$1,
        // Every 5th poster is missing, to show the fallback.
        icon: i % 5 == 3 ? null : _img('poster', id),
        rating: [7.8, 8.9, 6.4, 0.0, 7.1, 9.2][i % 6],
        added: now ~/ 1000 - i * 3600,
        backdrop: _img('backdrop', id));
  }
  for (var i = 0; i < _series.length; i++) {
    final id = 500 + i;
    item('series', id, _series[i], _seriesCats[i % _seriesCats.length].$1,
        icon: i % 6 == 4 ? null : _img('poster', id),
        rating: [8.1, 7.4, 9.0, 6.8][i % 4],
        added: now ~/ 1000 - i * 7200,
        backdrop: _img('backdrop', id),
        plot: 'قصة مشوقة عن صراع على السلطة والعائلة والخيانة عبر الأجيال. A gripping story across generations.',
        genre: 'دراما، تاريخي / Drama, History');
  }
  for (var i = 0; i < _channels.length; i++) {
    final id = 900 + i;
    item('live', id, _channels[i].$1, _channels[i].$2, icon: i % 4 == 2 ? null : _img('logo', id), num: i + 1);
    db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)', [id, now]);
    var t = DateTime.now().subtract(Duration(minutes: 20 + rnd.nextInt(60)));
    for (var k = 0; k < 8; k++) {
      final len = Duration(minutes: [30, 45, 60, 90, 120][(i + k) % 5]);
      final title = _programmes[(i + k) % _programmes.length];
      db.raw.execute('INSERT OR REPLACE INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, ?, ?)',
          [id, t.millisecondsSinceEpoch, t.add(len).millisecondsSinceEpoch, title, 'وصف البرنامج — programme details', normalizeForSearch(title)]);
      t = t.add(len);
    }
  }

  // Favourites, recents and continue watching.
  for (final id in [900, 904, 908]) {
    db.raw.execute('INSERT INTO favorites(kind, id, added_at) VALUES(?, ?, ?)', ['live', id, now]);
  }
  db.raw.execute('INSERT INTO favorites(kind, id, added_at) VALUES(?, ?, ?)', ['movie', 103, now]);
  db.setKv('recent_live', jsonEncode(['904', '900', '909', '912']));
  db.setKv('synced_at', '$now');
  db.setKv('exp_date', '${now ~/ 1000 + 86400 * 200}');
  void progress(String key, String kind, int itemId, String title, int pos, int dur,
          {int? seriesId, int? season, int? episode, String? subtitle, String? image}) =>
      db.raw.execute(
        'INSERT INTO progress(key, kind, item_id, series_id, season, episode, title, subtitle, image, ext, position_ms, duration_ms, watched, queued, updated_at) '
        'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)',
        [key, kind, itemId, seriesId, season, episode, title, subtitle, image, 'mkv', pos, dur, now],
      );
  progress(movieKey(102), 'movie', 102, displayTitle(_movies[2]), 3600000, 12000000, image: _img('poster', 102));
  progress(episodeKey(9003), 'episode', 9003, displayTitle(_series[0]), 900000, 2700000,
      seriesId: 500, season: 1, episode: 3, subtitle: 'S1:E3', image: _img('still', 9003));
  progress(movieKey(105), 'movie', 105, displayTitle(_movies[5]), 2000000, 10800000, image: _img('poster', 105));

  // Cached details so the details screens render without the network.
  db.raw.execute('INSERT INTO details(key, json, fetched_at) VALUES(?, ?, ?)', [
    'vod:102',
    jsonEncode({
      'info': {
        'plot': 'The final confrontation between the forces of good and evil fighting for control of the future of Middle-earth. '
            'Frodo and Sam reach Mordor in their quest to destroy the One Ring.',
        'genre': 'Adventure, Fantasy, Action',
        'rating': '8.9',
        'duration_secs': 12060,
        'releasedate': '2003-12-17',
        'backdrop_path': [_img('backdrop', 102)],
        'movie_image': _img('poster', 102),
        'cast': 'Elijah Wood, Viggo Mortensen, Ian McKellen, Orlando Bloom, Sean Astin',
        'director': 'Peter Jackson',
        'youtube_trailer': '',
      },
      'movie_data': {'stream_id': 102, 'container_extension': 'mkv'},
    }),
    now,
  ]);
  db.raw.execute('INSERT INTO details(key, json, fetched_at) VALUES(?, ?, ?)', [
    'series:500',
    jsonEncode({
      'info': {
        'plot': 'في القرن الحادي عشر، يقود حسن الصباح طائفة الحشاشين من قلعة ألموت، في صراع على السلطة والعقيدة يغيّر وجه المنطقة.',
        'genre': 'دراما، تاريخي',
        'cover': _img('poster', 500),
        'backdrop_path': [_img('backdrop', 500)],
        'cast': 'كريم عبد العزيز، فتحي عبد الوهاب، نيقولا معوض، أحمد عيد',
        'release_date': '2024-03-11',
        'youtube_trailer': '',
      },
      'episodes': {
        for (var s = 1; s <= 2; s++)
          '$s': [
            for (var e = 1; e <= 6; e++)
              {
                'id': '${9000 + s * 100 + e - 100}',
                'episode_num': e,
                'season': s,
                'title': e == 2 ? 'الحلقة $e: عنوان طويل جداً لحلقة فيها أحداث كتير ومش لازم يبان كله' : 'الحلقة $e',
                'container_extension': 'mkv',
                'info': {
                  'movie_image': e == 4 ? null : _img('still', 9000 + s * 100 + e - 100),
                  'plot': 'يواجه حسن الصباح تحدياً جديداً في الحلقة $e.',
                  'duration_secs': 2700,
                },
              },
          ],
      },
      'seasons': [],
    }),
    now,
  ]);
}

// ------------------------------------------------------------ artwork

const _artPalettes = [
  [Color(0xFF1B2A4A), Color(0xFFE0A458)],
  [Color(0xFF3A0F2E), Color(0xFFFF6B6B)],
  [Color(0xFF0F3B3A), Color(0xFF7FD1B9)],
  [Color(0xFF2B1B4F), Color(0xFF9D8CFF)],
  [Color(0xFF402218), Color(0xFFF2C14E)],
  [Color(0xFF13293D), Color(0xFF3E92CC)],
];

Future<List<int>> _art(int seed, int w, int h) async {
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  final pal = _artPalettes[seed % _artPalettes.length];
  final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
  c.drawRect(rect, Paint()..shader = ui.Gradient.linear(Offset.zero, Offset(w * 0.4, h.toDouble()), [pal[0], Colors.black]));
  final r = Random(seed);
  for (var i = 0; i < 5; i++) {
    c.drawCircle(
      Offset(r.nextDouble() * w, r.nextDouble() * h),
      (0.15 + r.nextDouble() * 0.45) * min(w, h),
      Paint()..color = pal[1].withValues(alpha: 0.10 + r.nextDouble() * 0.25),
    );
  }
  c.drawRect(
      Rect.fromLTWH(0, h * 0.55, w.toDouble(), h * 0.45),
      Paint()
        ..shader = ui.Gradient.linear(Offset(0, h * 0.55), Offset(0, h.toDouble()), [Colors.transparent, Colors.black54]));
  final img = await rec.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<void> _writeArt(String imagesDir) async {
  Future<void> put(String url, int seed, int w, int h) async {
    final f = File(p.join(imagesDir, md5.convert(utf8.encode(url)).toString()));
    await f.writeAsBytes(await _art(seed, w, h));
  }

  for (var i = 0; i < _movies.length; i++) {
    await put(_img('poster', 100 + i), i, 200, 300);
    await put(_img('backdrop', 100 + i), i + 3, 640, 360);
  }
  for (var i = 0; i < _series.length; i++) {
    await put(_img('poster', 500 + i), i + 1, 200, 300);
    await put(_img('backdrop', 500 + i), i + 2, 640, 360);
  }
  for (var i = 0; i < _channels.length; i++) {
    await put(_img('logo', 900 + i), i + 4, 120, 120);
  }
  for (var s = 1; s <= 2; s++) {
    for (var e = 1; e <= 6; e++) {
      await put(_img('still', 9000 + s * 100 + e - 100), s * 10 + e, 320, 180);
    }
  }
}

// ------------------------------------------------------------ harness

/// Loads every font the app bundles (and Material Icons) for real, so text
/// isn't drawn with the test font's boxes.
Future<void> _loadFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
  for (final family in manifest.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(family['family'] as String);
    for (final font in (family['fonts'] as List).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

Widget _host(Widget child, String lang) => RepaintBoundary(
      key: _shotKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        locale: Locale(lang),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: child,
      ),
    );

/// Lets real file I/O and image decoding finish, then paints frames.
/// (Image loads started inside the fake-async test zone only advance when
/// the test pumps, so alternate short real waits with pumps.)
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump(const Duration(milliseconds: 120));
  }
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _save(WidgetTester tester, String path) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(_shotKey));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    final f = File(path);
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes!.buffer.asUint8List());
  });
}

typedef _Screen = ({String name, Widget Function() build, Future<void> Function(WidgetTester)? act, bool app});

MediaItem _item(MediaKind kind, int id) => AppState.instance.catalog.item(kind, id)!;

final List<_Screen> _screens = [
  (name: '01-home', build: () => SahraApp(), act: null, app: true),
  (
    name: '01b-home-rows',
    build: () => SahraApp(),
    act: (tester) async {
      await tester.drag(find.byType(CustomScrollView).first, const Offset(0, -560));
      await tester.pump(const Duration(milliseconds: 600));
    },
    app: true,
  ),
  (name: '02-movies', build: () => SahraApp(initialTab: 'movies'), act: null, app: true),
  (name: '03-series', build: () => SahraApp(initialTab: 'series'), act: null, app: true),
  (name: '04-live', build: () => SahraApp(initialTab: 'live'), act: null, app: true),
  (
    name: '05-guide',
    build: () => GuideScreen(
          title: 'AR | مصر',
          channels: [for (var i = 0; i < _channels.length; i++) _item(MediaKind.live, 900 + i)],
        ),
    act: null,
    app: false,
  ),
  (name: '06-movie-details', build: () => MovieDetailsScreen(item: _item(MediaKind.movie, 102)), act: null, app: false),
  (name: '07-series-details', build: () => SeriesDetailsScreen(item: _item(MediaKind.series, 500)), act: null, app: false),
  (
    name: '08-search',
    build: () => SahraApp(initialTab: 'search'),
    act: (tester) async {
      await tester.enterText(find.byType(TextField).first, 'الفيل');
      await tester.pump(const Duration(milliseconds: 600));
    },
    app: true,
  ),
  (name: '09-settings', build: () => SahraApp(initialTab: 'settings'), act: null, app: true),
  (
    name: '10-account-switcher',
    build: () => Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Material(
              color: kSurface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              child: const SafeArea(child: Padding(padding: EdgeInsets.only(top: 24), child: AccountList())),
            ),
          ),
        ),
    act: null,
    app: false,
  ),
  (
    name: '11-reconnect-overlay',
    build: () => Builder(
          builder: (context) => Scaffold(
            backgroundColor: Colors.black,
            body: Stack(fit: StackFit.expand, children: [
              Image(image: FileImage(File(p.join(_dataDir, 'images', md5.convert(utf8.encode(_img('backdrop', 102))).toString()))), fit: BoxFit.cover),
              Align(
                alignment: const Alignment(0, -0.8),
                child: ReconnectChip(attempt: 6, ar: Localizations.localeOf(context).languageCode == 'ar', onRetry: () {}),
              ),
            ]),
          ),
        ),
    act: null,
    app: false,
  ),
  (name: '12-login', build: () => LoginScreen(), act: null, app: false),
  (name: '13-manage-content', build: () => const ManageContentScreen(), act: null, app: false),
  (
    name: '14-quality-picker',
    build: () => SahraApp(initialTab: 'live'),
    act: (tester) async {
      await tester.tap(find.text('beIN SPORTS 1').first, buttons: kSecondaryButton);
      await tester.pump(const Duration(milliseconds: 400));
    },
    app: true,
  ),
  (
    name: '16-shortcuts',
    build: () => const Scaffold(body: ShortcutsPanel()),
    act: null,
    app: false,
  ),
  (
    name: '17-welcome-tips',
    build: () => Scaffold(
          body: Builder(
            builder: (c) => Center(child: TextButton(onPressed: () => showFirstRunTips(c), child: const Text('open'))),
          ),
        ),
    act: (tester) async {
      await tester.tap(find.text('open'));
      await tester.pump(const Duration(milliseconds: 400));
    },
    app: false,
  ),
  (
    name: '18-settings-appearance',
    build: () => SahraApp(initialTab: 'settings'),
    act: (tester) async {
      await tester.tap(find.byKey(const ValueKey('settings-section-appearance')));
      await tester.pump(const Duration(milliseconds: 400));
    },
    app: true,
  ),
  (
    name: '15-subtitles',
    build: () => Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Material(
              color: kSurface,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
              child: const Padding(
                padding: EdgeInsets.only(top: 24),
                child: SubtitleSearchPanel(
                  apiKey: 'test',
                  title: 'The Lord of the Rings',
                  initialResults: [
                    SubtitleResult(fileId: 1, language: 'ar', release: 'The.Lord.of.the.Rings.2003.Extended.1080p.BluRay', downloads: 15420),
                    SubtitleResult(fileId: 2, language: 'ar', release: 'LOTR.RotK.WEB-DL.ar', downloads: 3210),
                    SubtitleResult(fileId: 3, language: 'en', release: 'The.Return.of.the.King.2003.1080p.BluRay.x264', downloads: 98000, hearingImpaired: true),
                    SubtitleResult(fileId: 4, language: 'en', release: 'LOTR.ROTK.Extended.Edition.720p', downloads: 41000),
                  ],
                ),
              ),
            ),
          ),
        ),
    act: null,
    app: false,
  ),
];

late String _dataDir;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final tmp = await Directory.systemTemp.createTemp('sahra-shots-');
    _dataDir = tmp.path;
    // Two playlists; the first has the seeded library.
    final secrets = MemorySecretStore();
    final store = await AccountStore.open(_dataDir, secrets);
    final home = await store.add(
        const Account(server: 'http://panel.sahra.test:8080', username: 'ahmed', password: 'x'),
        name: 'البيت — Home');
    await store.add(const Account(server: 'http://office.example.tv', username: 'office', password: 'y'), name: 'Office');
    await store.add(const Account(server: 'http://family.example.tv', username: 'family', password: 'z'), name: 'Family');
    store.activeId = home.id;
    final db = Db.open(store.dbPath(home.id));
    _seed(db);
    db.raw.dispose();
    store.global.raw.dispose();
    await Directory(p.join(_dataDir, 'images')).create(recursive: true);
    await _writeArt(p.join(_dataDir, 'images'));
    await _loadFonts();
    await AppState.instance.initWith(_dataDir, secrets);
  });

  for (final lang in ['ar', 'en']) {
    for (final size in _sizes.entries) {
      for (final screen in _screens) {
        testWidgets('${screen.name} $lang ${size.key}', (tester) async {
          await _shoot(tester, screen, lang, size, p.join(_outDir.path, lang, size.key));
        }, timeout: const Timeout(Duration(minutes: 2)));
      }
    }
  }

  // Light theme: the main screens again, to check contrast in light mode.
  const lightScreens = {'01-home', '04-live', '05-guide', '06-movie-details', '07-series-details', '09-settings', '16-shortcuts', '18-settings-appearance'};
  for (final lang in ['ar', 'en']) {
    final size = _sizes.entries.first;
    for (final screen in _screens.where((s) => lightScreens.contains(s.name))) {
      testWidgets('${screen.name} $lang ${size.key} light', (tester) async {
        final before = Palette.current;
        Palette.current = Palette.light;
        try {
          await _shoot(tester, screen, lang, size, p.join(_outDir.path, 'light', lang, size.key));
        } finally {
          Palette.current = before;
        }
      }, timeout: const Timeout(Duration(minutes: 2)));
    }
  }
}

Future<void> _shoot(WidgetTester tester, _Screen screen, String lang, MapEntry<String, Size> size, String dir) async {
  final app = AppState.instance;
  app.locale = Locale(lang);
  tester.view.physicalSize = size.value;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final errors = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) => errors.add(d.exceptionAsString().split('\n').first);
  try {
    await tester.pumpWidget(screen.app
        ? RepaintBoundary(key: _shotKey, child: screen.build())
        : _host(screen.build(), lang));
    await tester.pump(const Duration(milliseconds: 300));
    if (screen.act != null) await screen.act!(tester);
    await _settle(tester);
    await _save(tester, p.join(dir, '${screen.name}.png'));
  } finally {
    FlutterError.onError = previous;
  }
  final pending = tester.takeException();
  if (pending != null) errors.add('$pending'.split('\n').first);

  // Dispose the screen so its timers are cancelled.
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));

  if (errors.isNotEmpty) {
    final log = File(p.join(_outDir.path, 'errors.txt'));
    await tester.runAsync(() async {
      await log.parent.create(recursive: true);
      await log.writeAsString('${screen.name} $lang ${size.key}: ${errors.toSet().join(' | ')}\n', mode: FileMode.append);
    });
  }
  expect(errors.toSet(), isEmpty, reason: 'layout errors on ${screen.name} ($lang, ${size.key})');
}
