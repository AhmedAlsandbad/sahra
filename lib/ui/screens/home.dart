import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/moods.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../data/progress_repo.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../../state/home_rows.dart';
import '../../state/prefs.dart';
import '../launcher.dart';
import '../widgets/backdrop.dart';
import '../widgets/ui_kit.dart';
import 'browse.dart';
import 'customize_home.dart';
import 'multiview.dart';
import 'upcoming.dart';
import '../../data/tmdb.dart' show NextAir;
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/smooth_scroll.dart';
import '../../core/bidi.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        if (app.catalog.isEmpty) return const _FirstSync();
        return ValueListenableBuilder<int>(
          valueListenable: app.layoutTick,
          builder: (context, _, __) => ValueListenableBuilder<int>(
            valueListenable: app.progressTick,
            builder: (context, _, __) => ValueListenableBuilder<int>(
              valueListenable: app.traktTick,
              builder: (context, _, __) => const _HomeBody(),
            ),
          ),
        );
      },
    );
  }
}

class _HomeBody extends StatefulWidget {
  const _HomeBody();

  @override
  State<_HomeBody> createState() => _HomeBodyState();
}

class _HomeBodyState extends State<_HomeBody> {
  final _sc = SmoothScrollController();

  @override
  void initState() {
    super.initState();
    // Keep the Trakt watchlist row fresh (at most every 30 minutes).
    final trakt = AppState.instance.trakt;
    if (trakt.connected && trakt.watchlistStale) {
      unawaited(AppState.instance.syncTraktWatchlist());
    }
  }

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  final app = AppState.instance;
  List<MediaItem> _featured = const [];
  List<String> _rows = const [];
  final Map<String, List<MediaItem>> _catalogRows = {};
  int _version = -1;

  // Progress-based rows, recomputed only when progress changes (not on scroll).
  int _pv = -1;
  List<ProgressEntry> _cont = const [];
  List<(MediaItem, SeriesProgress)> _watching = const [];
  List<MediaItem> _favs = const [];
  List<PeerProgress> _peerCont = const [];
  List<PeerResult> _peerNew = const [];
  List<MediaItem> _live = const [];
  List<MediaItem> _recentChannels = const [];
  List<MediaItem> _watchlist = const [];
  Set<int> _watchedMovies = const {};

  // "Picked for you": TMDB recommendations for the title played last,
  // limited to what this playlist actually has.
  (MediaKind, int)? _becauseSeed;
  String? _becauseTitle;
  List<MediaItem> _because = const [];

  // Saved multiview layouts with their channels resolved.
  List<(SavedMultiview, List<MediaItem>)> _multiviews = const [];

  void _loadBecause() {
    if (!_rows.contains('because') || !app.tmdb.enabled) return;
    final seed = app.progress.lastTitle();
    if (seed == null || seed == _becauseSeed) return;
    _becauseSeed = seed;
    final item = app.catalog.item(seed.$1, seed.$2);
    if (item == null) return;
    unawaited(() async {
      final info = await app.tmdb.fetch(
        type: seed.$1 == MediaKind.series ? 'tv' : 'movie',
        // Own cache key: a miss here must not hide TMDB art on the details page.
        cacheKey: 'pick:${seed.$1.key}:${item.id}',
        tmdbId: item.tmdb,
        title: item.title,
        year: item.year,
        language: app.locale.languageCode,
      );
      if (!mounted || info == null || _becauseSeed != seed) return;
      final picks = app.tmdb.inLibrary(info.related, seed.$1).where((m) => m.id != item.id).toList();
      setState(() {
        _because = picks;
        _becauseTitle = item.title;
      });
    }());
  }

  void _openMultiview(BuildContext context, List<MediaItem> channels, {String? layout}) {
    final seen = <int>{};
    final pool = [
      for (final m in [
        ...channels,
        ...app.catalog.favorites(kind: MediaKind.live),
        ...app.catalog.byIds(MediaKind.live, app.prefs.recentLive),
      ])
        if (seen.add(m.id)) m,
    ];
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => MultiviewScreen(initial: channels, pool: pool, initialLayout: layout),
    ));
  }

  Future<void> _removeMultiview(BuildContext context, SavedMultiview saved) async {
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.ar ? 'تشيل "${saved.name}"؟' : 'Remove "${saved.name}"?'),
        content: Text(s.ar ? 'القنوات نفسها مش هتتمسح.' : 'The channels themselves stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(s.ar ? 'شيل' : 'Remove')),
        ],
      ),
    );
    if (ok != true) return;
    app.prefs.removeMultiview(saved.key);
    app.layoutTick.value++;
  }

  void _prepareProgress() {
    final v = app.progressTick.value * 1000000 + app.catalogTick.value * 1000 + app.traktTick.value;
    if (_pv == v) return;
    _pv = v;
    // One set for every poster badge on the page (local + Trakt).
    _watchedMovies = app.watchedMovieIds;
    _cont = app.progress.continueWatching(limit: 20);
    _watching = [
      for (final w in app.progress.watchingSeries(limit: 20))
        if (app.catalog.item(MediaKind.series, w.seriesId) case final m?) (m, w),
    ];
    // One favourites query, split by kind here instead of querying twice.
    final allFavs = app.catalog.favorites();
    _favs = allFavs.where((m) => m.kind != MediaKind.live).toList();
    // Favourite channels first, then recently watched ones.
    final seen = <int>{};
    _live = [
      for (final m in [
        ...allFavs.where((m) => m.kind == MediaKind.live),
        ...app.catalog.byIds(MediaKind.live, app.prefs.recentLive),
      ])
        if (seen.add(m.id)) m,
    ].take(16).toList();
    _recentChannels = app.catalog.byIds(MediaKind.live, app.prefs.recentLive).take(16).toList();
    // Trakt watchlist entries that exist in this playlist's library.
    final seenWl = <String>{};
    _watchlist = [
      for (final e in app.trakt.cachedWatchlist())
        if (app.catalog.findByRef(e['type'] == 'show' ? MediaKind.series : MediaKind.movie,
                tmdb: e['tmdb'] as String?, title: '${e['title']}', year: e['year'] as String?)
            case final m?)
          if (seenWl.add('${m.kind.key}:${m.id}')) m,
    ].take(30).toList();
    _featured = _curateHero();
  }

  /// Netflix-style billboard curation: score a wide candidate pool instead
  /// of taking the six most recent. Rating and recency dominate; TMDB art
  /// (logo/backdrop), plot/genre metadata and quality break ties. Titles
  /// already watched sink, titles in progress are left to Continue, and
  /// one franchise gets one slot. Falls back to recent titles when the
  /// pool is thin (new playlist, no backdrops yet).
  List<MediaItem> _curateHero() {
    final pool = <String, MediaItem>{};
    void addAll(Iterable<MediaItem> items) {
      for (final m in items) {
        pool['${m.kind.key}:${m.id}'] = m;
      }
    }

    addAll(app.db.raw
        .select("SELECT * FROM items WHERE kind IN ('series','movie') AND backdrop LIKE 'http%' "
            'ORDER BY added DESC LIMIT 120')
        .map(MediaItem.fromRow));
    addAll(app.db.raw
        .select("SELECT * FROM items WHERE kind IN ('series','movie') AND backdrop LIKE 'http%' "
            'AND rating > 0 AND rating < 10 ORDER BY rating DESC, added DESC LIMIT 60')
        .map(MediaItem.fromRow));
    if (pool.isEmpty) {
      return dedupeItems(app.catalog.recent(MediaKind.series, limit: 30), limit: 6);
    }

    final watched = <String>{};
    final inProgress = <String>{};
    for (final r in app.db.raw.select(
        'SELECT kind, item_id, series_id, watched FROM progress WHERE watched = 1 OR position_ms >= 30000')) {
      final key = r['kind'] == 'movie' ? 'movie:${r['item_id']}' : 'series:${r['series_id']}';
      ((r['watched'] as int? ?? 0) == 1 ? watched : inProgress).add(key);
    }

    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final thisYear = DateTime.now().year;
    double score(MediaItem m) {
      var s = 0.0;
      if (m.hasRating) s += pow(m.rating / 10, 1.5).toDouble() * 45;
      if (m.added > 0) {
        final ageDays = max(0, nowSec - m.added) / 86400;
        s += 30 * exp(-ageDays / 45);
      }
      if (m.tmdb != null && m.tmdb!.isNotEmpty) s += 8; // logo + HD backdrop likely
      if (m.plot != null && m.plot!.isNotEmpty) s += 4;
      if (m.genre != null && m.genre!.isNotEmpty) s += 2;
      if (m.quality >= 3) s += 4;
      if (m.quality >= 4) s += 3;
      final year = int.tryParse(m.year ?? '');
      if (year != null && year >= thisYear - 1) {
        s += 5;
      } else if (year != null && year >= thisYear - 3) {
        s += 2;
      }
      final key = '${m.kind.key}:${m.id}';
      if (watched.contains(key)) s -= 60;
      if (inProgress.contains(key)) s -= 100;
      return s;
    }

    String franchise(MediaItem m) {
      var base = m.dedupeKey.split('|').first;
      final stripped = base.replaceAll(RegExp(r'\s+(\d+|ii|iii|iv|v|vi|vii|viii|ix|x)$'), '');
      if (stripped.length >= 3) base = stripped;
      return base;
    }

    final ranked = dedupeItems(pool.values).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    final out = <MediaItem>[];
    final seenFranchise = <String>{};
    for (final m in ranked) {
      if (out.length >= 6) break;
      if (!seenFranchise.add(franchise(m))) continue;
      out.add(m);
    }
    // Keep the billboard mixed: if one kind swept the board, swap the last
    // slot for the best title of the other kind.
    if (out.length == 6 && out.every((m) => m.kind == out.first.kind)) {
      final other = ranked.where((m) => m.kind != out.first.kind && !out.contains(m)).firstOrNull;
      if (other != null) out[5] = other;
    }
    if (out.length < 6) {
      final have = {for (final m in out) '${m.kind.key}:${m.id}'};
      for (final m in dedupeItems([
        ...app.catalog.recent(MediaKind.series, limit: 30),
        ...app.catalog.recent(MediaKind.movie, limit: 30),
      ])) {
        if (out.length >= 6) break;
        if (have.add('${m.kind.key}:${m.id}')) out.add(m);
      }
    }
    return out;
  }

  /// Catalog-derived rows only change after a sync or a layout edit, so they
  /// are computed once and reused across rebuilds (no DB work while scrolling).
  void _prepare() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    _catalogRows.clear();

    _rows = HomeRows.current(app);
    // Other playlists only change when the user switches to one, which
    // bumps catalogTick, so these are read here, once per sync/switch.
    _peerCont = _rows.contains('peer_continue') ? app.continueInOtherPlaylists() : const [];
    _peerNew = _rows.contains('peer_new') ? app.newInOtherPlaylists() : const [];
    _multiviews = [
      for (final m in app.prefs.savedMultiviews)
        if (app.catalog.byIds(MediaKind.live, m.ids) case final channels when channels.isNotEmpty) (m, channels),
    ];
    for (final id in _rows) {
      switch (id) {
        case 'top10':
          _catalogRows[id] = _top10();
        case 'new_series':
          _catalogRows[id] = dedupeItems(app.catalog.recent(MediaKind.series, limit: 80), limit: 30);
        case 'new_movies':
          _catalogRows[id] = dedupeItems(app.catalog.recent(MediaKind.movie, limit: 80), limit: 30);
        case 'top_rated':
          _catalogRows[id] = dedupeItems(
              app.catalog.items(MediaKind.movie, sort: SortMode.rating, limit: 120).where((m) => m.hasRating),
              limit: 30);
        default:
          final c = HomeRows.parseCat(id);
          if (c != null) {
            _catalogRows[id] = dedupeItems(app.catalog.items(c.$1, categoryId: c.$2, limit: 80), limit: 30);
          }
      }
    }
  }

  /// A real Top 10: movies and series together, ranked by rating tempered
  /// by recency, so a fresh 8.5 beats a stale 9.2 and an unrated upload
  /// doesn't chart on arrival alone. Titles under 6.5 only fill slots when
  /// the playlist has too few rated titles to chart ten.
  List<MediaItem> _top10() {
    final pool = <String, MediaItem>{};
    for (final kind in [MediaKind.movie, MediaKind.series]) {
      for (final m in [
        ...app.catalog.recent(kind, limit: 80),
        ...app.catalog.items(kind, sort: SortMode.rating, limit: 80).where((m) => m.hasRating),
      ]) {
        pool['${m.kind.key}:${m.id}'] = m;
      }
    }
    final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    double score(MediaItem m) {
      final ageDays = m.added > 0 ? max(0, nowSec - m.added) / 86400 : 365.0;
      final recency = 0.55 + 0.45 * exp(-ageDays / 90);
      final rating = m.hasRating ? m.rating : 5.0;
      return pow(rating, 1.6).toDouble() * recency;
    }

    final ranked = dedupeItems(pool.values).toList()
      ..sort((a, b) => score(b).compareTo(score(a)));
    final charted = ranked.where((m) => m.hasRating && m.rating >= 6.5).take(10).toList();
    if (charted.length < 10) {
      final have = {for (final m in charted) '${m.kind.key}:${m.id}'};
      for (final m in ranked) {
        if (charted.length >= 10) break;
        if (have.add('${m.kind.key}:${m.id}')) charted.add(m);
      }
    }
    return charted;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    _prepare();
    _prepareProgress();
    _loadBecause();
    final inset = TopInset.of(context);
    final resumeSeries = _rows.contains('continue')
        ? {for (final entry in _cont) entry.seriesId}
        : const <int?>{};

    // Cross-row dedupe: a title appears in one shelf only. Continue keeps
    // everything it has; then Watching, My List, Trakt watchlist and
    // Because claim theirs before Top 10 and the catalog rows, whatever
    // order the user arranged the shelves in. Only visible rows claim.
    final claimed = <String>{
      if (_rows.contains('continue'))
        for (final e in _cont)
          e.kind == 'movie' ? 'movie:${e.itemId}' : 'series:${e.seriesId}',
    };
    List<MediaItem> claim(List<MediaItem> items) => [
          for (final m in items)
            if (claimed.add('${m.kind.key}:${m.id}')) m,
        ];
    final watching = _rows.contains('watching')
        ? _watching.where((row) => !resumeSeries.contains(row.$1.id)).toList()
        : const <(MediaItem, SeriesProgress)>[];
    for (final row in watching) {
      claimed.add('series:${row.$1.id}');
    }
    final visible = <String, List<MediaItem>>{};
    if (_rows.contains('mylist')) visible['mylist'] = claim(_favs);
    if (_rows.contains('trakt_watchlist')) visible['trakt_watchlist'] = claim(_watchlist);
    if (_rows.contains('because')) visible['because'] = claim(_because);
    if (_rows.contains('top10')) visible['top10'] = claim(_catalogRows['top10'] ?? const []);
    for (final id in _rows) {
      if (_catalogRows.containsKey(id) && !visible.containsKey(id)) {
        visible[id] = claim(_catalogRows[id]!);
      }
    }

    void seeAll(MediaKind kind, {String? categoryId, SortMode? sort}) {
      Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => BrowseScreen(kind: kind, initialCategoryId: categoryId, initialSort: sort),
      ));
    }

    Widget rowFor(String id) {
      switch (id) {
        case 'continue':
          final cont = _cont;
          return ShelfRow(
            title: s.continueWatching,
            count: cont.length,
            height: 236,
            itemWidth: 290,
            builder: (c, i) => ContinueCard(
              key: ValueKey(cont[i].key),
              entry: cont[i],
              onTap: () => resumeEntry(c, cont[i]),
            ),
          );
        case 'watching':
          return ShelfRow(
            title: s.watchingNow,
            count: watching.length,
            builder: (c, i) {
              final (m, p) = watching[i];
              return PosterCard(
                key: ValueKey('watching:${m.kind.key}:${m.id}'),
                item: m,
                progress: p.total == null ? null : p.fraction,
                badge: p.total == null ? '${p.watched}' : '${p.watched}/${p.total}',
                onTap: () => openItem(c, m),
              );
            },
          );
        case 'live_now':
          final live = _live;
          return ShelfRow(
            title: HomeRows.label(app, s, id),
            count: live.length,
            height: 132,
            itemWidth: 300,
            builder: (c, i) => LiveNowCard(
                key: ValueKey('live-now:${live[i].id}'), item: live[i], onTap: () => playLive(c, live[i], list: live)),
          );
        case 'recent_channels':
          final recent = _recentChannels;
          return ShelfRow(
            title: HomeRows.label(app, s, id),
            count: recent.length,
            height: 132,
            itemWidth: 300,
            builder: (c, i) => LiveNowCard(
                key: ValueKey('recent-channel:${recent[i].id}'),
                item: recent[i],
                onTap: () => playLive(c, recent[i], list: recent)),
          );
        case 'trakt_watchlist':
          return _posterRow(HomeRows.label(app, s, id), visible[id] ?? const []);
        case 'because':
          final t = _becauseTitle;
          return _posterRow(
              t == null ? HomeRows.label(app, s, id) : (s.ar ? 'علشان اتفرجت على $t' : 'Because you watched $t'),
              visible[id] ?? const []);
        case 'mood':
          return _MoodRow(title: HomeRows.label(app, s, id));
        case 'upcoming':
          return _UpcomingRow(title: HomeRows.label(app, s, id));
        case 'multiviews':
          final views = _multiviews;
          return ShelfRow(
            title: HomeRows.label(app, s, id),
            count: views.length,
            height: 196,
            itemWidth: 280,
            builder: (c, i) {
              final (saved, channels) = views[i];
              return _MultiviewTile(
                key: ValueKey(saved.key),
                saved: saved,
                channels: channels,
                onTap: () => _openMultiview(c, channels, layout: saved.layout),
                onRemove: () => _removeMultiview(c, saved),
              );
            },
          );
        case 'mylist':
          return _posterRow(s.favorites, visible[id] ?? const []);
        case 'peer_continue':
          final cont = _peerCont;
          return ShelfRow(
            title: HomeRows.label(app, s, id),
            count: cont.length,
            builder: (c, i) {
              final p = cont[i];
              final e = p.entry;
              final ep = e.kind == 'episode' && e.season != null && e.episode != null
                  ? 'S${e.season}E${e.episode} · '
                  : '';
              return PosterCard(
                key: ValueKey('${p.account.id}:${e.key}'),
                item: p.item,
                otherPlaylist: true,
                progress: e.durationMs > 0 ? e.fraction : null,
                badge: '$ep${p.account.name}',
                onTap: () => app.resumeFromPlaylist(p, resumeEntry),
              );
            },
          );
        case 'peer_new':
          final fresh = _peerNew;
          return ShelfRow(
            title: HomeRows.label(app, s, id),
            count: fresh.length,
            builder: (c, i) {
              final r = fresh[i];
              return PosterCard(
                key: ValueKey('${r.account.id}:${r.item.kind.key}:${r.item.id}'),
                item: r.item,
                otherPlaylist: true,
                badge: r.account.name,
                onTap: () => app.openFromPlaylist(r, openItem),
              );
            },
          );
        case 'top10':
          final top = visible[id] ?? const [];
          return ShelfRow(
            title: s.ar ? 'الأعلى تقييماً دلوقتي: Top 10' : 'Top 10 right now',
            count: top.length,
            height: 272,
            itemWidth: 250,
            builder: (c, i) => Column(
              key: ValueKey('top10:${top[i].kind.key}:${top[i].id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: Top10Card(rank: i + 1, item: top[i], onTap: () => openItem(c, top[i]))),
                const SizedBox(height: 6),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: SizedBox(
                    width: 145,
                    child: BidiText(
                      top[i].year == null ? top[i].title : '${top[i].title} · ${top[i].year}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TypeScale.caption.copyWith(color: kMuted, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ],
            ),
          );
        default:
          final items = visible[id] ?? const [];
          VoidCallback? onSeeAll;
          switch (id) {
            case 'new_series':
              onSeeAll = () => seeAll(MediaKind.series);
            case 'new_movies':
              onSeeAll = () => seeAll(MediaKind.movie);
            case 'top_rated':
              onSeeAll = () => seeAll(MediaKind.movie, sort: SortMode.rating);
            default:
              final cat = HomeRows.parseCat(id);
              if (cat != null) onSeeAll = () => seeAll(cat.$1, categoryId: cat.$2);
          }
          return _posterRow(HomeRows.label(app, s, id), items, onSeeAll: onSeeAll);
      }
    }

    return CustomScrollView(
      controller: _sc,
      key: const PageStorageKey<String>('home-scroll'),
      cacheExtent: 320,
      slivers: [
        if (_featured.isNotEmpty)
          // Full-bleed billboard under the transparent top bar.
          SliverToBoxAdapter(child: HeroCarousel(items: _featured, topInset: inset))
        else
          SliverToBoxAdapter(child: SizedBox(height: inset)),
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
        SliverList.builder(
          itemCount: _rows.length,
          findChildIndexCallback: (key) {
            if (key is! PageStorageKey<String>) return null;
            final index = _rows.indexOf(key.value);
            return index < 0 ? null : index;
          },
          itemBuilder: (c, i) {
            final id = _rows[i];
            return KeyedSubtree(key: PageStorageKey<String>(id), child: rowFor(id));
          },
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(32, 30, 32, 56),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CustomizeHomeScreen()),
                ),
                icon: const Icon(Icons.tune_rounded),
                label: Text(s.customizeHome),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _posterRow(String title, List<MediaItem> items, {VoidCallback? onSeeAll}) {
    final s = S.of(context);
    final showSeeAll = onSeeAll != null && items.isNotEmpty;
    return ShelfRow(
      title: title,
      count: items.length + (showSeeAll ? 1 : 0),
      builder: (c, i) {
        if (i >= items.length) {
          return _SeeAllTile(key: const ValueKey('see-all'), label: s.seeAll, onTap: onSeeAll!);
        }
        return PosterCard(
          key: ValueKey('poster:${items[i].kind.key}:${items[i].id}'),
          item: items[i],
          watched: items[i].kind == MediaKind.movie && _watchedMovies.contains(items[i].id),
          onTap: () => openItem(c, items[i]),
        );
      },
    );
  }
}

/// End-of-shelf tile that opens the full browser for the row's scope.
class _SeeAllTile extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _SeeAllTile({super.key, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // Bottom inset matches the poster caption area, so the tile aligns
    // with the poster art beside it.
    return Padding(
      padding: const EdgeInsets.only(bottom: 44),
      child: Hoverable(
        radius: BorderRadius.circular(Radii.m),
        onTap: onTap,
        child: DecoratedBox(
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(Radii.m),
          border: Border.all(color: kFg.withValues(alpha: 0.08)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(color: kAccent, width: 1.6),
              ),
              child: Icon(rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
                  color: kAccent, size: 30),
            ),
            const SizedBox(height: Space.m),
            Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          ],
        ),
        ),
      ),
    );
  }
}

/// A saved multiview: the channel logos in their 2x2 layout and its name.
/// Right-click or long-press removes it.
class _MultiviewTile extends StatelessWidget {
  final SavedMultiview saved;
  final List<MediaItem> channels;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  const _MultiviewTile({
    super.key,
    required this.saved,
    required this.channels,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(Radii.m);
    return GestureDetector(
      onSecondaryTap: onRemove,
      onLongPress: onRemove,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: Hoverable(
            radius: radius,
            onTap: onTap,
            child: ClipRRect(
              borderRadius: radius,
              child: ColoredBox(
                color: kSurface2,
                child: GridView.count(
                  crossAxisCount: 2,
                  childAspectRatio: 16 / 9,
                  physics: const NeverScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(6),
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                  children: [
                    for (var i = 0; i < 4; i++)
                      DecoratedBox(
                        decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(6)),
                        child: i < channels.length
                            ? Padding(
                                padding: const EdgeInsets.all(8),
                                child: NetImage(channels[i].image,
                                    fit: BoxFit.contain, decodeWidth: 96, fallbackText: channels[i].title),
                              )
                            : const SizedBox.shrink(),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(saved.name, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

/// Full-bleed billboard that slowly cross-fades between a few featured
/// titles (pauses on hover, static when the platform asks for reduced
/// motion).
class HeroCarousel extends StatefulWidget {
  final List<MediaItem> items;
  final double topInset;
  const HeroCarousel({super.key, required this.items, this.topInset = 0});

  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel> {
  int _index = 0;
  bool _paused = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 9), (_) {
      if (!mounted || _paused || widget.items.length < 2) return;
      if (!TickerMode.getNotifier(context).value) return;
      if (MediaQuery.disableAnimationsOf(context)) return;
      setState(() => _index = (_index + 1) % widget.items.length);
      _precacheNext();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _precacheNext();
  }

  /// Warm the next billboard's backdrop during this one's dwell, at the
  /// exact decode size ArtBackdrop will request, so the crossfade never
  /// waits on network/decode. Provider art only — the TMDB HD backdrop
  /// resolves inside HeroBanner and swaps in gaplessly.
  void _precacheNext() {
    if (widget.items.length < 2) return;
    final next = widget.items[(_index + 1) % widget.items.length];
    final url = next.backdrop ?? next.image;
    if (url == null || !(url.startsWith('http://') || url.startsWith('https://'))) return;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final w = min(1920, (1280 * dpr).round());
    unawaited(precacheImage(
      ResizeImage(DiskCachedImage(url), width: w, allowUpscaling: false),
      context,
      onError: (_, __) {},
    ));
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (_index >= items.length) _index = 0;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 600;
    final h = compact
        ? (size.height * 0.64).clamp(420.0, 560.0)
        // About 60% so the first row (usually Continue watching) peeks
        // above the fold on the first screen.
        : (size.height * 0.60).clamp(420.0, 680.0);
    final reduce = MediaQuery.disableAnimationsOf(context);
    final item = items[_index];
    return MouseRegion(
      onEnter: (_) => _paused = true,
      onExit: (_) => _paused = false,
      child: SizedBox(
        height: h,
        child: Stack(fit: StackFit.expand, children: [
          AnimatedSwitcher(
            duration: reduce ? Duration.zero : Motion.crossfade,
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            layoutBuilder: (current, previous) =>
                Stack(fit: StackFit.expand, children: [...previous, if (current != null) current]),
            child: RepaintBoundary(
              key: ValueKey('${item.kind.key}:${item.id}'),
              child: HeroBanner(item: item, height: h, topInset: widget.topInset),
            ),
          ),
          if (items.length > 1)
            PositionedDirectional(
              end: Space.gutter(size.width),
              bottom: compact ? Space.xl : Space.xxxl,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                for (var i = 0; i < items.length; i++)
                  Semantics(
                    button: true,
                    label: '${i + 1} / ${items.length}',
                    child: GestureDetector(
                      onTap: () => setState(() => _index = i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 10),
                        child: AnimatedContainer(
                          duration: Motion.medium,
                          curve: Motion.standard,
                          width: i == _index ? 26 : 8,
                          height: 4,
                          decoration: BoxDecoration(
                            color: i == _index ? kText : kText.withValues(alpha: 0.35),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}

/// Netflix-style billboard with HD backdrop + title logo (via TMDB if set).
class HeroBanner extends StatefulWidget {
  final MediaItem item;
  final double? height;
  final double topInset;
  HeroBanner({super.key, required this.item, this.height, this.topInset = 0});

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> {
  TmdbInfo? _tmdb;
  bool _starting = false;
  late bool _fav = AppState.instance.catalog.isFavorite(widget.item.kind, widget.item.id);

  @override
  void initState() {
    super.initState();
    AppState.instance.progressTick.addListener(_onProgressTick);
    _load();
  }

  @override
  void dispose() {
    AppState.instance.progressTick.removeListener(_onProgressTick);
    super.dispose();
  }

  /// My List may have been toggled elsewhere (poster menu, details):
  /// refresh the hero button instead of showing the old state.
  void _onProgressTick() {
    if (!mounted) return;
    final on =
        AppState.instance.catalog.isFavorite(widget.item.kind, widget.item.id);
    if (on != _fav) setState(() => _fav = on);
  }

  @override
  void didUpdateWidget(HeroBanner old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id || old.item.kind != widget.item.kind) {
      _tmdb = null;
      _fav = AppState.instance.catalog.isFavorite(widget.item.kind, widget.item.id);
      _load();
    }
  }

  Future<void> _load() async {
    final app = AppState.instance;
    final it = widget.item;
    final info = await app.tmdb.fetch(
      type: it.kind == MediaKind.movie ? 'movie' : 'tv',
      cacheKey: '${it.kind.key}:${it.id}',
      tmdbId: it.tmdb,
      title: it.name,
      year: it.year,
      language: app.locale.languageCode,
    );
    if (mounted && widget.item.id == it.id && widget.item.kind == it.kind && info != null) {
      setState(() => _tmdb = info);
    }
  }

  Future<void> _playFeatured() async {
    if (_starting) return;
    final item = widget.item;
    final app = AppState.instance;
    setState(() => _starting = true);
    try {
      if (item.kind == MediaKind.movie) {
        final details = app.catalog.cachedDetails('vod:${item.id}');
        await playMovie(context, item, details);
      } else if (item.kind == MediaKind.series) {
        final details = await app.catalog.details(
          'series:${item.id}', () => app.api.seriesInfo(item.id));
        final episodes = parseEpisodes(details);
        if (!mounted) return;
        if (episodes.isEmpty) {
          openItem(context, item);
          return;
        }
        app.progress.setSeriesTotal(item.id, episodes.length);
        await playEpisode(context, show: item, details: details, episodes: episodes,
            index: nextEpisodeIndex(item.id, episodes));
      }
    } catch (_) {
      if (mounted) openItem(context, item);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final size = MediaQuery.sizeOf(context);
    final h = widget.height ?? (size.height * 0.62).clamp(380.0, 640.0);
    final plot = _tmdb?.overview ?? it.plot;
    final compact = size.width < 600;
    final gutter = Space.gutter(size.width);
    final genres = (_tmdb?.genres ?? const <String>[]).isNotEmpty
        ? _tmdb!.genres.take(3).join(' · ')
        : (it.genre?.split(RegExp(r'[,/،]')).map((g) => g.trim()).where((g) => g.isNotEmpty).take(3).join(' · '));
    // Movies always carry a quality label; series only when the provider
    // name actually claims FHD/4K, so the badge means something.
    final quality = (it.kind == MediaKind.movie || it.quality >= 3) ? qualityLabel(it.quality) : null;

    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ArtBackdrop(hd: _tmdb?.backdrop, fallback: it.backdrop, poster: _tmdb?.poster ?? it.image),
          PositionedDirectional(
            start: gutter,
            bottom: compact ? 56 : 88,
            width: compact ? size.width - gutter * 2 : min(600.0, size.width * 0.5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(it.kind == MediaKind.series ? s.series : s.movies,
                    style: TypeScale.label.copyWith(color: kAccent, letterSpacing: 0.6)),
                const SizedBox(height: Space.s),
                if (_tmdb?.logo != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: compact ? 78 : 130, maxWidth: compact ? size.width * 0.7 : 420),
                    child: NetImage(_tmdb!.logo, fit: BoxFit.contain, decodeWidth: 440, filterQuality: FilterQuality.medium,
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context))),
                  )
                else
                  BidiText(it.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (compact ? TypeScale.headline : TypeScale.display).copyWith(
                          color: kText, shadows: Palette.current.isDark ? const [Shadow(blurRadius: 24, color: Colors.black54)] : null)),
                const SizedBox(height: Space.m),
                MetaLine(items: [
                  if (it.hasRating) MetaItem.rating(it.rating),
                  if (it.year != null) MetaItem.text(it.year!),
                  if (quality != null) MetaItem.badge(quality),
                  if (genres != null && genres.isNotEmpty) MetaItem.text(genres),
                ]),
                if (plot != null) ...[
                  const SizedBox(height: Space.m),
                  BidiText(plot,
                      maxLines: compact ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TypeScale.body.copyWith(color: kText.withValues(alpha: 0.86), fontSize: compact ? 13.5 : 15.5)),
                ],
                SizedBox(height: compact ? Space.l : Space.xl),
                Wrap(
                  spacing: Space.m,
                  runSpacing: Space.s,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: kText,
                        foregroundColor: kBg,
                        minimumSize: const Size(132, 50),
                      ),
                      onPressed: _starting ? null : _playFeatured,
                      icon: _starting
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.play_arrow_rounded, size: 28),
                      label: Text(s.play, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    ),
                    GlassButton(
                      icon: Icons.info_outline_rounded,
                      label: s.moreInfo,
                      onPressed: () => openItem(context, it),
                    ),
                    GlassButton(
                      icon: _fav ? Icons.check_rounded : Icons.add_rounded,
                      label: _fav ? s.removeFav : s.addFav,
                      onPressed: () {
                        setState(() => _fav = AppState.instance.toggleMyList(it.kind, it.id));
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FirstSync extends StatelessWidget {
  const _FirstSync();

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    return ValueListenableBuilder<SyncState>(
      valueListenable: app.sync,
      builder: (context, st, _) {
        if (st.running) {
          return EmptyState(
            icon: Icons.cloud_download_rounded,
            title: s.ar ? 'بنجهّز مكتبتك' : 'Getting your library ready',
            message: s.firstSync,
            action: SizedBox(
              width: 220,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(minHeight: 4, color: kAccent, backgroundColor: kSurface2),
              ),
            ),
          );
        }
        return EmptyState(
          icon: st.error != null ? Icons.wifi_off_rounded : Icons.video_library_outlined,
          title: st.error != null
              ? (s.ar ? 'مقدرناش نوصل للسيرفر' : "Couldn't reach your provider")
              : (s.ar ? 'المكتبة فاضية' : 'Your library is empty'),
          message: st.error ?? s.emptyLibrary,
          action: FilledButton.icon(
            onPressed: app.refreshCatalog,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.retry),
          ),
        );
      },
    );
  }
}


/// "What's your mood?": chips for the moods this library can really back
/// (enough titles tagged with those genres), and the best-rated unwatched
/// titles for the one you pick. Hides itself when no mood has enough.
class _MoodRow extends StatefulWidget {
  final String title;
  const _MoodRow({required this.title});

  @override
  State<_MoodRow> createState() => _MoodRowState();
}

class _MoodRowState extends State<_MoodRow> {
  final app = AppState.instance;
  int _catalogKey = -1;
  Map<String, List<MediaItem>> _raw = const {};
  String? _pick;

  /// Reads the moods again on a background isolate when the library
  /// changes; watched films are filtered out at build time.
  void _maybeLoad() {
    final k = app.catalogTick.value;
    if (k == _catalogKey) return;
    _catalogKey = k;
    unawaited(moodPicksInBackground(app.db.path).then((v) {
      if (mounted) setState(() => _raw = v);
    }).catchError((_) {}));
  }

  List<(Mood, List<MediaItem>)> get _offered {
    final watched = app.watchedMovieIds;
    return [
      for (final m in moods)
        if ([for (final i in _raw[m.id] ?? const <MediaItem>[]) if (i.kind != MediaKind.movie || !watched.contains(i.id)) i]
            case final items when items.length >= moodMinTitles)
          (m, items.take(40).toList()),
    ];
  }

  @override
  Widget build(BuildContext context) {
    _maybeLoad();
    final offered = _offered;
    if (offered.isEmpty) return const SizedBox.shrink();
    final s = S.of(context);
    final picked = offered.firstWhere((o) => o.$1.id == _pick, orElse: () => offered.first);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: EdgeInsetsDirectional.fromSTEB(
            Space.gutter(MediaQuery.sizeOf(context).width), Space.s100, Space.gutter(MediaQuery.sizeOf(context).width), 0),
        child: Wrap(spacing: Space.s100, runSpacing: Space.s100, children: [
          for (final (m, _) in offered)
            ChoiceChip(
              label: Text(m.label(s.ar)),
              selected: m.id == picked.$1.id,
              onSelected: (_) => setState(() => _pick = m.id),
            ),
        ]),
      ),
      ShelfRow(
        key: ValueKey('mood:${picked.$1.id}'),
        title: '${widget.title} · ${picked.$1.label(s.ar)}',
        count: picked.$2.length,
        builder: (c, i) => PosterCard(
          key: ValueKey('mood:${picked.$2[i].kind.key}:${picked.$2[i].id}'),
          item: picked.$2[i],
          onTap: () => openItem(c, picked.$2[i]),
        ),
      ),
    ]);
  }
}


/// "Coming up": the next announced episode of shows you follow, with its
/// date on the poster; See all opens the full calendar. Hides when empty.
class _UpcomingRow extends StatefulWidget {
  final String title;
  const _UpcomingRow({required this.title});

  @override
  State<_UpcomingRow> createState() => _UpcomingRowState();
}

class _UpcomingRowState extends State<_UpcomingRow> {
  final app = AppState.instance;
  List<(MediaItem, NextAir)> _items = const [];
  int _key = -1;

  void _maybeLoad() {
    final k = app.catalogTick.value * 1000 + app.progressTick.value;
    if (k == _key) return;
    _key = k;
    unawaited(loadUpcoming(app, ahead: const Duration(days: 30)).then((v) {
      if (mounted) setState(() => _items = v);
    }));
  }

  @override
  Widget build(BuildContext context) {
    _maybeLoad();
    if (_items.isEmpty) return const SizedBox.shrink();
    final s = S.of(context);
    final loc = MaterialLocalizations.of(context);
    return ShelfRow(
      title: widget.title,
      count: _items.length + 1,
      builder: (c, i) {
        if (i == _items.length) {
          return Center(
            child: TextButton(
              onPressed: () =>
                  Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => const UpcomingScreen())),
              child: Text(s.ar ? 'التقويم كله' : 'Full calendar'),
            ),
          );
        }
        final (m, n) = _items[i];
        return PosterCard(
          key: ValueKey('upcoming:${m.id}'),
          item: m,
          badge: upcomingBadge(n, loc),
          onTap: () => openItem(c, m),
        );
      },
    );
  }
}
