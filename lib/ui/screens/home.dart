import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../data/progress_repo.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';

class HomeScreen extends StatelessWidget {
  HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        if (app.catalog.isEmpty) return const _FirstSync();
        return ValueListenableBuilder<int>(
          valueListenable: app.progressTick,
          builder: (context, _, __) => const _HomeBody(),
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
  List<MediaItem> _featured = const [];
  List<(String, List<MediaItem>)> _categoryRows = const [];
  int _catalogVersion = -1;

  /// Catalog-derived rows only change after a sync, so cache them.
  void _prepare() {
    final app = AppState.instance;
    if (_catalogVersion == app.catalogTick.value) return;
    _catalogVersion = app.catalogTick.value;

    final rows = app.db.raw
        .select("SELECT * FROM items WHERE kind IN ('series','movie') AND backdrop IS NOT NULL "
            'ORDER BY added DESC LIMIT 40')
        .map(MediaItem.fromRow)
        .toList();
    var featured = dedupeItems(rows, limit: 6);
    if (featured.isEmpty) {
      featured = dedupeItems(app.catalog.recent(MediaKind.series, limit: 20), limit: 6);
    }
    if (featured.isEmpty) {
      featured = dedupeItems(app.catalog.recent(MediaKind.movie, limit: 20), limit: 6);
    }
    _featured = featured;

    final out = <(String, List<MediaItem>)>[];
    for (final kind in [MediaKind.series, MediaKind.movie]) {
      var added = 0;
      for (final c in app.catalog.categories(kind)) {
        if (added >= 4) break;
        final items = dedupeItems(app.catalog.items(kind, categoryId: c.id, limit: 60), limit: 24);
        if (items.length < 8) continue;
        out.add((c.title, items));
        added++;
      }
    }
    _categoryRows = out;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    _prepare();

    final cont = app.progress.continueWatching();
    final watching = app.progress.watchingSeries(limit: 20);
    final watchingItems = <(MediaItem, SeriesProgress)>[
      for (final w in watching)
        if (app.catalog.item(MediaKind.series, w.seriesId) case final m?) (m, w),
    ];
    final series = dedupeItems(app.catalog.recent(MediaKind.series, limit: 60), limit: 30);
    final movies = dedupeItems(app.catalog.recent(MediaKind.movie, limit: 60), limit: 30);
    final top = dedupeItems(
      app.catalog.items(MediaKind.movie, sort: SortMode.rating, limit: 80).where((m) => m.rating > 0),
      limit: 30,
    );
    final top10 = dedupeItems(
      app.catalog.items(MediaKind.series, sort: SortMode.rating, limit: 60).where((m) => m.rating > 0),
      limit: 10,
    );
    final favs = app.catalog.favorites();
    final inset = TopInset.of(context);

    return CustomScrollView(
      slivers: [
        if (_featured.isNotEmpty)
          SliverToBoxAdapter(child: HeroCarousel(items: _featured))
        else
          SliverToBoxAdapter(child: SizedBox(height: inset)),
        SliverToBoxAdapter(
          child: ShelfRow(
            title: s.continueWatching,
            count: cont.length,
            height: 236,
            itemWidth: 290,
            builder: (c, i) => ContinueCard(entry: cont[i], onTap: () => resumeEntry(c, cont[i])),
          ),
        ),
        SliverToBoxAdapter(
          child: ShelfRow(
            title: s.watchingNow,
            count: watchingItems.length,
            builder: (c, i) {
              final (m, p) = watchingItems[i];
              return PosterCard(
                item: m,
                progress: p.total == null ? null : p.fraction,
                badge: p.total == null ? '${p.watched}' : '${p.watched}/${p.total}',
                onTap: () => openItem(c, m),
              );
            },
          ),
        ),
        SliverToBoxAdapter(child: _posterRow(s.favorites, favs)),
        SliverToBoxAdapter(
          child: ShelfRow(
            title: s.top10,
            count: top10.length,
            height: 230,
            itemWidth: 250,
            builder: (c, i) => Top10Card(rank: i + 1, item: top10[i], onTap: () => openItem(c, top10[i])),
          ),
        ),
        SliverToBoxAdapter(child: _posterRow(s.recentSeries, series)),
        SliverToBoxAdapter(child: _posterRow(s.recentMovies, movies)),
        SliverToBoxAdapter(child: _posterRow(s.topRated, top)),
        for (final (title, items) in _categoryRows)
          SliverToBoxAdapter(child: _posterRow(title, items)),
        SliverToBoxAdapter(child: SizedBox(height: 56)),
      ],
    );
  }

  Widget _posterRow(String title, List<MediaItem> items) => ShelfRow(
        title: title,
        count: items.length,
        builder: (c, i) => PosterCard(item: items[i], onTap: () => openItem(c, items[i])),
      );
}

/// Auto-rotating billboard (pauses while hovered), Shahid / Netflix style.
class HeroCarousel extends StatefulWidget {
  final List<MediaItem> items;
  HeroCarousel({super.key, required this.items});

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
    _timer = Timer.periodic(Duration(seconds: 9), (_) {
      if (!mounted || _paused || widget.items.length < 2) return;
      // Don't rotate while this tab is hidden.
      if (!TickerMode.getNotifier(context).value) return;
      setState(() => _index = (_index + 1) % widget.items.length);
    });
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
    return MouseRegion(
      onEnter: (_) => _paused = true,
      onExit: (_) => _paused = false,
      child: Stack(
        children: [
          AnimatedSwitcher(
            duration: Duration(milliseconds: 700),
            child: HeroBanner(key: ValueKey('${items[_index].kind.key}:${items[_index].id}'), item: items[_index]),
          ),
          if (items.length > 1)
            PositionedDirectional(
              end: 40,
              bottom: 52,
              child: Row(
                children: [
                  for (var i = 0; i < items.length; i++)
                    GestureDetector(
                      onTap: () => setState(() => _index = i),
                      child: AnimatedContainer(
                        duration: Duration(milliseconds: 250),
                        margin: EdgeInsets.symmetric(horizontal: 3),
                        width: i == _index ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: i == _index ? kAccent : Color(0x80FFFFFF),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Netflix-style billboard with HD backdrop + title logo (via TMDB if set).
class HeroBanner extends StatefulWidget {
  final MediaItem item;
  HeroBanner({super.key, required this.item});

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> {
  TmdbInfo? _tmdb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(HeroBanner old) {
    super.didUpdateWidget(old);
    if (old.item.id != widget.item.id) {
      _tmdb = null;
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
    if (mounted && info != null) setState(() => _tmdb = info);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final size = MediaQuery.sizeOf(context);
    final h = (size.height * 0.62).clamp(380.0, 640.0);
    final backdrop = _tmdb?.backdrop ?? it.backdrop ?? it.image;
    final plot = _tmdb?.overview ?? it.plot;

    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NetImage(backdrop, fallbackText: null, alignment: Alignment.topCenter),
          // bottom fade into background
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0x660A0B10), kBg],
                stops: [0.35, 0.72, 1],
              ),
            ),
          ),
          // side fade behind the text
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart.resolve(Directionality.of(context)),
                end: AlignmentDirectional.centerEnd.resolve(Directionality.of(context)),
                colors: [Color(0xE60A0B10), Color(0x000A0B10)],
                stops: [0.0, 0.65],
              ),
            ),
          ),
          PositionedDirectional(
            start: 40,
            bottom: 44,
            width: min(560.0, size.width * 0.55),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_tmdb?.logo != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: 130, maxWidth: 420),
                    child: NetImage(_tmdb!.logo, fit: BoxFit.contain,
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context))),
                  )
                else
                  Text(it.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 42, fontWeight: FontWeight.w900, height: 1.1,
                          shadows: [Shadow(blurRadius: 18, color: Colors.black54)])),
                SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  children: [
                    if (it.rating > 0)
                      Text('★ ${it.rating.toStringAsFixed(1)}',
                          style: TextStyle(color: kAccent, fontWeight: FontWeight.w800)),
                    if (it.year != null) Text(it.year!, style: TextStyle(color: Colors.white70)),
                    if ((_tmdb?.genres ?? []).isNotEmpty)
                      Text(_tmdb!.genres.take(3).join(' • '),
                          style: TextStyle(color: Colors.white70)),
                  ],
                ),
                if (plot != null) ...[
                  SizedBox(height: 10),
                  Text(plot,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 15, height: 1.5, color: Color(0xE6FFFFFF))),
                ],
                SizedBox(height: 20),
                Row(
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () => openItem(context, it),
                      icon: Icon(Icons.play_arrow_rounded, size: 28),
                      label: Text(s.play,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                    ),
                    SizedBox(width: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Color(0x66808080),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => openItem(context, it),
                      icon: Icon(Icons.info_outline_rounded),
                      label: Text(s.moreInfo,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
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
      builder: (context, st, _) => Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (st.running) ...[
                SizedBox(
                    width: 42, height: 42, child: CircularProgressIndicator(color: kAccent)),
                SizedBox(height: 20),
                Text(s.firstSync,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 16, color: kMuted)),
              ] else ...[
                Icon(Icons.cloud_off_rounded, size: 48, color: kMuted),
                SizedBox(height: 14),
                Text(st.error ?? s.emptyLibrary,
                    textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
                SizedBox(height: 16),
                FilledButton(onPressed: app.refreshCatalog, child: Text(s.retry)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
