import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';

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
  MediaItem? _featured;
  int _catalogVersion = -1;

  void _pickFeatured() {
    final app = AppState.instance;
    if (_catalogVersion == app.catalogTick.value && _featured != null) return;
    _catalogVersion = app.catalogTick.value;
    final rows = app.db.raw.select(
        "SELECT * FROM items WHERE kind = 'series' AND backdrop IS NOT NULL "
        'ORDER BY added DESC LIMIT 10');
    if (rows.isNotEmpty) {
      _featured = MediaItem.fromRow(rows.elementAt(Random().nextInt(rows.length)));
    } else {
      _featured = app.catalog.featured();
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    _pickFeatured();

    final cont = app.progress.continueWatching();
    final movies = app.catalog.recent(MediaKind.movie, limit: 30);
    final series = app.catalog.recent(MediaKind.series, limit: 30);
    final topMovies = app.catalog
        .items(MediaKind.movie, sort: SortMode.rating, limit: 30)
        .where((m) => m.rating > 0)
        .toList();
    final favs = app.catalog.favorites();

    return CustomScrollView(
      slivers: [
        if (_featured != null) SliverToBoxAdapter(child: HeroBanner(item: _featured!)),
        SliverToBoxAdapter(
          child: ShelfRow(
            title: s.continueWatching,
            count: cont.length,
            height: 230,
            itemWidth: 290,
            builder: (c, i) => ContinueCard(entry: cont[i], onTap: () => resumeEntry(c, cont[i])),
          ),
        ),
        SliverToBoxAdapter(child: _posterRow(s.favorites, favs)),
        SliverToBoxAdapter(child: _posterRow(s.recentSeries, series)),
        SliverToBoxAdapter(child: _posterRow(s.recentMovies, movies)),
        SliverToBoxAdapter(
          child: _posterRow(s.ar ? 'الأعلى تقييماً' : 'Top rated', topMovies),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }

  Widget _posterRow(String title, List<MediaItem> items) => ShelfRow(
        title: title,
        count: items.length,
        builder: (c, i) => PosterCard(item: items[i], onTap: () => openItem(c, items[i])),
      );
}

/// Netflix-style billboard with HD backdrop + title logo (via TMDB if set).
class HeroBanner extends StatefulWidget {
  final MediaItem item;
  const HeroBanner({super.key, required this.item});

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
          const DecoratedBox(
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
                colors: const [Color(0xE60A0B10), Color(0x000A0B10)],
                stops: const [0.0, 0.65],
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
                    constraints: const BoxConstraints(maxHeight: 130, maxWidth: 420),
                    child: NetImage(_tmdb!.logo, fit: BoxFit.contain,
                        alignment: AlignmentDirectional.centerStart.resolve(Directionality.of(context))),
                  )
                else
                  Text(it.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 42, fontWeight: FontWeight.w900, height: 1.1,
                          shadows: [Shadow(blurRadius: 18, color: Colors.black54)])),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  children: [
                    if (it.rating > 0)
                      Text('★ ${it.rating.toStringAsFixed(1)}',
                          style: const TextStyle(color: kAccent, fontWeight: FontWeight.w800)),
                    if (it.year != null) Text(it.year!, style: const TextStyle(color: Colors.white70)),
                    if ((_tmdb?.genres ?? const []).isNotEmpty)
                      Text(_tmdb!.genres.take(3).join(' • '),
                          style: const TextStyle(color: Colors.white70)),
                  ],
                ),
                if (plot != null) ...[
                  const SizedBox(height: 10),
                  Text(plot,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, height: 1.5, color: Color(0xE6FFFFFF))),
                ],
                const SizedBox(height: 20),
                Row(
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                      ),
                      onPressed: () => openItem(context, it),
                      icon: const Icon(Icons.play_arrow_rounded, size: 28),
                      label: Text(s.play,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                    ),
                    const SizedBox(width: 12),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0x66808080),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => openItem(context, it),
                      icon: const Icon(Icons.info_outline_rounded),
                      label: Text(s.ar ? 'تفاصيل' : 'More info',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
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
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (st.running) ...[
                const SizedBox(
                    width: 42, height: 42, child: CircularProgressIndicator(color: kAccent)),
                const SizedBox(height: 20),
                Text(s.firstSync,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 16, color: kMuted)),
              ] else ...[
                const Icon(Icons.cloud_off_rounded, size: 48, color: kMuted),
                const SizedBox(height: 14),
                Text(st.error ?? s.emptyLibrary,
                    textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
                const SizedBox(height: 16),
                FilledButton(onPressed: app.refreshCatalog, child: Text(s.retry)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
