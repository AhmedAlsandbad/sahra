import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import 'details_common.dart';

class SeriesDetailsScreen extends StatefulWidget {
  final MediaItem item;
  const SeriesDetailsScreen({super.key, required this.item});

  @override
  State<SeriesDetailsScreen> createState() => _SeriesDetailsScreenState();
}

class _SeriesDetailsScreenState extends State<SeriesDetailsScreen> {
  final app = AppState.instance;
  Map<String, dynamic>? _details;
  List<EpisodeInfo> _episodes = const [];
  TmdbInfo? _tmdb;
  List<MediaItem> _related = const [];
  bool _loading = true;
  int? _season;
  late bool _fav = app.catalog.isFavorite(MediaKind.series, widget.item.id);

  Map<String, dynamic> get _info =>
      _details?['info'] is Map ? Map<String, dynamic>.from(_details!['info'] as Map) : const {};

  @override
  void initState() {
    super.initState();
    final cached = app.catalog.cachedDetails('series:${widget.item.id}');
    if (cached != null) _apply(cached);
    _load();
  }

  void _apply(Map<String, dynamic> d) {
    _details = d;
    _episodes = parseEpisodes(d);
    if (_season == null && _episodes.isNotEmpty) {
      _season = _episodes[nextEpisodeIndex(widget.item.id, _episodes)].season;
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final d = await app.catalog
          .details('series:${widget.item.id}', () => app.api.seriesInfo(widget.item.id),
              maxAge: const Duration(hours: 6));
      _apply(d);
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loading = false);

    final tmdb = await app.tmdb.fetch(
      type: 'tv',
      cacheKey: 'series:${widget.item.id}',
      tmdbId: showTmdbFrom(_details, widget.item),
      title: widget.item.name,
      year: widget.item.year,
      language: app.locale.languageCode,
    );
    if (!mounted || tmdb == null) return;
    setState(() {
      _tmdb = tmdb;
      _related = app.tmdb.inLibrary(tmdb.related, MediaKind.series)
          .where((m) => m.id != widget.item.id)
          .toList();
    });
  }

  void _play(int index, {bool fromStart = false}) => playEpisode(
        context,
        show: widget.item,
        details: _details,
        episodes: _episodes,
        index: index,
        fromStart: fromStart,
      );

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final info = _info;
    final seasons = _episodes.map((e) => e.season).toSet().toList()..sort();

    final genre = (_tmdb?.genres.isNotEmpty ?? false)
        ? _tmdb!.genres.take(3).join(' / ')
        : (toStr(info['genre']) ?? it.genre);
    final rating = _tmdb?.vote ?? it.rating;
    final meta = <String>[
      if (rating > 0) '★ ${rating.toStringAsFixed(1)}',
      if (it.year != null) it.year!,
      if (seasons.isNotEmpty) s.ar ? '${seasons.length} مواسم' : '${seasons.length} seasons',
      if (genre != null) genre,
    ];
    final backdrop = _tmdb?.backdrop ?? firstStr(info['backdrop_path']) ?? it.backdrop ?? it.image;

    return Scaffold(
      body: ValueListenableBuilder<int>(
        valueListenable: app.progressTick,
        builder: (context, _, __) {
          final progress = app.progress.forSeries(it.id);
          final nextIdx = _episodes.isEmpty ? -1 : nextEpisodeIndex(it.id, _episodes);
          final next = nextIdx >= 0 ? _episodes[nextIdx] : null;
          final nextProg = next == null ? null : progress[next.id];
          final started = progress.values.any((p) => !p.queued);
          final resumable =
              nextProg != null && !nextProg.watched && nextProg.positionMs > 30000;
          final label = next == null
              ? s.play
              : started
                  ? '${s.resume} ${s.se(next.season, next.number)}'
                  : '${s.play} ${s.se(next.season, next.number)}';
          final eps = _episodes.where((e) => e.season == _season).toList();

          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: DetailHeader(
                  title: it.name,
                  backdrop: backdrop,
                  logo: _tmdb?.logo,
                  meta: meta,
                  plot: _tmdb?.overview ?? toStr(info['plot']) ?? it.plot,
                  actions: [
                    PlayButton(
                      label: label,
                      progress: resumable ? nextProg!.fraction : null,
                      onPressed: next == null ? null : () => _play(nextIdx),
                    ),
                    SecondaryButton(
                      icon: _fav ? Icons.check_rounded : Icons.add_rounded,
                      label: _fav ? s.removeFav : s.addFav,
                      onPressed: () => setState(
                          () => _fav = app.catalog.toggleFavorite(MediaKind.series, it.id)),
                    ),
                  ],
                  below: next != null && started
                      ? Text(next.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: Colors.white70))
                      : null,
                ),
              ),

              // ---- Episodes header + season picker
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(40, 20, 40, 8),
                  child: Row(
                    children: [
                      Text(s.ar ? 'الحلقات' : 'Episodes',
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                      const Spacer(),
                      if (seasons.length > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            color: kSurface2,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: kStroke),
                          ),
                          child: DropdownButton<int>(
                            value: _season,
                            underline: const SizedBox.shrink(),
                            dropdownColor: kSurface2,
                            items: [
                              for (final n in seasons)
                                DropdownMenuItem(value: n, child: Text('${s.season} $n')),
                            ],
                            onChanged: (v) => setState(() => _season = v),
                          ),
                        )
                      else if (seasons.length == 1)
                        Text('${s.season} ${seasons.first}',
                            style: const TextStyle(color: kMuted)),
                    ],
                  ),
                ),
              ),

              if (_episodes.isEmpty)
                SliverToBoxAdapter(
                  child: _loading
                      ? LoadState(loading: true, onRetry: _load)
                      : Padding(
                          padding: const EdgeInsets.all(40),
                          child: Center(
                              child: Text(s.noEpisodes, style: const TextStyle(color: kMuted)))),
                )
              else
                SliverList.builder(
                  itemCount: eps.length,
                  itemBuilder: (context, i) {
                    final e = eps[i];
                    final idx = _episodes.indexOf(e);
                    return _EpisodeRow(
                      ep: e,
                      fallbackImage: backdrop ?? it.image,
                      progress: progress[e.id],
                      isNext: idx == nextIdx && started,
                      onTap: () => _play(idx),
                      onToggleWatched: () {
                        final p = progress[e.id];
                        if (p == null) {
                          app.progress.save(ProgressEntry(
                            key: episodeKey(e.id),
                            kind: 'episode',
                            itemId: e.id,
                            seriesId: it.id,
                            season: e.season,
                            episode: e.number,
                            title: it.name,
                            subtitle: 'S${e.season}:E${e.number} · ${e.title}',
                            image: e.image ?? it.image,
                            ext: e.ext,
                            positionMs: 1,
                            durationMs: 1,
                            watched: true,
                            updatedAt: DateTime.now().millisecondsSinceEpoch,
                          ));
                        } else {
                          app.progress.setWatched(p.key, !p.watched);
                        }
                        app.bumpProgress();
                      },
                    );
                  },
                ),

              SliverToBoxAdapter(
                child: CastSection(
                  cast: _tmdb?.cast ?? const [],
                  fallback: toStr(info['cast']),
                ),
              ),
              SliverToBoxAdapter(child: MoreLikeThis(items: _related)),
              const SliverToBoxAdapter(child: SizedBox(height: 60)),
            ],
          );
        },
      ),
    );
  }
}

class _EpisodeRow extends StatefulWidget {
  final EpisodeInfo ep;
  final String? fallbackImage;
  final ProgressEntry? progress;
  final bool isNext;
  final VoidCallback onTap;
  final VoidCallback onToggleWatched;

  const _EpisodeRow({
    required this.ep,
    required this.fallbackImage,
    required this.progress,
    required this.isNext,
    required this.onTap,
    required this.onToggleWatched,
  });

  @override
  State<_EpisodeRow> createState() => _EpisodeRowState();
}

class _EpisodeRowState extends State<_EpisodeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final e = widget.ep;
    final p = widget.progress;
    final watched = p?.watched ?? false;
    final frac = watched ? 1.0 : (p == null || p.queued ? 0.0 : p.fraction);
    final mins = e.durationSecs != null ? (e.durationSecs! / 60).round() : null;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(horizontal: 28, vertical: 4),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _hover || widget.isNext ? kSurface2 : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: widget.isNext ? kAccent.withValues(alpha: 0.5) : Colors.transparent),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 34,
                child: Padding(
                  padding: const EdgeInsets.only(top: 30),
                  child: Text('${e.number}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 22, color: kMuted, fontWeight: FontWeight.w700)),
                ),
              ),
              const SizedBox(width: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 180,
                  height: 101,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetImage(e.image ?? widget.fallbackImage, decodeWidth: 180),
                      if (_hover)
                        const ColoredBox(
                          color: Color(0x66000000),
                          child: Center(
                            child: Icon(Icons.play_circle_fill_rounded, size: 42, color: Colors.white),
                          ),
                        ),
                      if (frac > 0)
                        Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(frac)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(e.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
                        ),
                        if (mins != null && mins > 0)
                          Text(s.minutes(mins), style: const TextStyle(color: kMuted)),
                        IconButton(
                          tooltip: watched ? 'Unwatched' : 'Watched',
                          visualDensity: VisualDensity.compact,
                          onPressed: widget.onToggleWatched,
                          icon: Icon(
                            watched ? Icons.check_circle_rounded : Icons.check_circle_outline_rounded,
                            color: watched ? kAccent : kMuted,
                            size: 22,
                          ),
                        ),
                      ],
                    ),
                    if (e.plot != null)
                      Text(e.plot!,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: kMuted, fontSize: 13.5, height: 1.5)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
