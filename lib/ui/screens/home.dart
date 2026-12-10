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
import '../../state/home_rows.dart';
import '../launcher.dart';
import '../widgets/backdrop.dart';
import 'customize_home.dart';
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
            builder: (context, _, __) => _HomeBody(),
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

  void _prepareProgress() {
    final v = app.progressTick.value * 1000 + app.catalogTick.value;
    if (_pv == v) return;
    _pv = v;
    _cont = app.progress.continueWatching(limit: 20);
    _watching = [
      for (final w in app.progress.watchingSeries(limit: 20))
        if (app.catalog.item(MediaKind.series, w.seriesId) case final m?) (m, w),
    ];
    _favs = app.catalog.favorites().where((m) => m.kind != MediaKind.live).toList();
  }

  /// Catalog-derived rows only change after a sync or a layout edit, so they
  /// are computed once and reused across rebuilds (no DB work while scrolling).
  void _prepare() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    _catalogRows.clear();

    final art = app.db.raw
        .select("SELECT * FROM items WHERE kind IN ('series','movie') AND backdrop IS NOT NULL "
            'ORDER BY added DESC LIMIT 60')
        .map(MediaItem.fromRow);
    var featured = dedupeItems(art, limit: 6);
    if (featured.isEmpty) featured = dedupeItems(app.catalog.recent(MediaKind.series, limit: 30), limit: 6);
    _featured = featured;

    _rows = HomeRows.current(app);
    for (final id in _rows) {
      switch (id) {
        case 'top10':
          _catalogRows[id] = dedupeItems(app.catalog.recent(MediaKind.series, limit: 40), limit: 10);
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

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    _prepare();
    _prepareProgress();
    final inset = TopInset.of(context);
    final resumeSeries = _rows.contains('continue')
        ? {for (final entry in _cont) entry.seriesId}
        : const <int?>{};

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
          final watching = _watching.where((row) => !resumeSeries.contains(row.$1.id)).toList();
          return ShelfRow(
            title: s.watchingNow,
            count: watching.length,
            builder: (c, i) {
              final (m, p) = watching[i];
              return PosterCard(
                item: m,
                progress: p.total == null ? null : p.fraction,
                badge: p.total == null ? '${p.watched}' : '${p.watched}/${p.total}',
                onTap: () => openItem(c, m),
              );
            },
          );
        case 'mylist':
          final favs = _favs;
          return _posterRow(s.favorites, favs);
        case 'top10':
          final top = _catalogRows[id] ?? const [];
          return ShelfRow(
            title: s.top10,
            count: top.length,
            height: 230,
            itemWidth: 250,
            builder: (c, i) => Top10Card(rank: i + 1, item: top[i], onTap: () => openItem(c, top[i])),
          );
        default:
          return _posterRow(HomeRows.label(app, s, id), _catalogRows[id] ?? const []);
      }
    }

    return CustomScrollView(
      controller: _sc,
      key: const PageStorageKey<String>('home-scroll'),
      cacheExtent: 600,
      slivers: [
        if (_featured.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.only(top: inset),
            sliver: SliverToBoxAdapter(child: HeroCarousel(items: _featured)),
          )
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

  Widget _posterRow(String title, List<MediaItem> items) => ShelfRow(
        title: title,
        count: items.length,
        builder: (c, i) => PosterCard(item: items[i], onTap: () => openItem(c, items[i])),
      );
}

/// Shahid / Apple TV style slider: big rounded cards with the neighbours
/// peeking in from the sides; auto-advances and pauses on hover.
class HeroCarousel extends StatefulWidget {
  final List<MediaItem> items;
  const HeroCarousel({super.key, required this.items});

  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<HeroCarousel> {
  final _ctrl = PageController(viewportFraction: 0.88);
  int _index = 0;
  bool _paused = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!mounted || _paused || widget.items.length < 2 || !_ctrl.hasClients) return;
      if (!TickerMode.getNotifier(context).value) return;
      final next = (_index + 1) % widget.items.length;
      _ctrl.animateToPage(next, duration: const Duration(milliseconds: 650), curve: Curves.easeInOutCubic);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _go(int i) => _ctrl.animateToPage(i, duration: const Duration(milliseconds: 450), curve: Curves.easeOutCubic);

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 600;
    final h = compact
        ? (size.height * 0.55).clamp(300.0, 440.0)
        : (size.height * 0.56).clamp(340.0, 600.0);
    return MouseRegion(
      onEnter: (_) => _paused = true,
      onExit: (_) => _paused = false,
      child: Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(children: [
          SizedBox(
            height: h,
            child: Stack(children: [
              PageView.builder(
                controller: _ctrl,
                itemCount: items.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (c, i) => AnimatedBuilder(
                  animation: _ctrl,
                  builder: (c, child) {
                    var page = _index.toDouble();
                    if (_ctrl.hasClients && _ctrl.position.haveDimensions) page = _ctrl.page ?? page;
                    final t = compact ? 1.0 : (1 - (page - i).abs() * 0.08).clamp(0.9, 1.0);
                    return Transform.scale(scale: t, child: child);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: RepaintBoundary(
                        child: HeroBanner(
                          key: ValueKey('${items[i].kind.key}:${items[i].id}'),
                          item: items[i],
                          height: h,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (items.length > 1 && !compact) ...[
                Positioned(left: 4, top: 0, bottom: 0, child: Center(child: _arrow(Icons.chevron_left_rounded, () => _go((_index - 1 + items.length) % items.length)))),
                Positioned(right: 4, top: 0, bottom: 0, child: Center(child: _arrow(Icons.chevron_right_rounded, () => _go((_index + 1) % items.length)))),
              ],
            ]),
          ),
          if (items.length > 1)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                for (var i = 0; i < items.length; i++)
                  GestureDetector(
                    onTap: () => _go(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 250),
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      width: i == _index ? 24 : 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: i == _index ? kAccent : const Color(0x55FFFFFF),
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }

  Widget _arrow(IconData icon, VoidCallback onTap) => Material(
        color: const Color(0x66000000),
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(6), child: Icon(icon, color: Colors.white, size: 30)),
        ),
      );
}

/// Netflix-style billboard with HD backdrop + title logo (via TMDB if set).
class HeroBanner extends StatefulWidget {
  final MediaItem item;
  final double? height;
  HeroBanner({super.key, required this.item, this.height});

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> {
  TmdbInfo? _tmdb;
  bool _starting = false;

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

    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ArtBackdrop(hd: _tmdb?.backdrop, fallback: it.backdrop, poster: _tmdb?.poster ?? it.image),
          PositionedDirectional(
            start: compact ? 20 : 40,
            bottom: compact ? 24 : 44,
            width: compact ? size.width * 0.72 : min(560.0, size.width * 0.55),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_tmdb?.logo != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: compact ? 78 : 130, maxWidth: compact ? size.width * 0.7 : 420),
                    child: NetImage(_tmdb!.logo, fit: BoxFit.contain,
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context))),
                  )
                else
                  BidiText(it.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: compact ? 26 : 42, fontWeight: FontWeight.w900, height: 1.1,
                          shadows: [Shadow(blurRadius: 18, color: Colors.black54)])),
                SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  children: [
                    if (it.hasRating)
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
                  BidiText(plot,
                      maxLines: compact ? 2 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: compact ? 13 : 15, height: 1.4, color: const Color(0xE6FFFFFF))),
                ],
                SizedBox(height: compact ? 12 : 20),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: _starting ? null : _playFeatured,
                      icon: _starting
                          ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.play_arrow_rounded, size: 28),
                      label: Text(s.play,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                    ),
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
