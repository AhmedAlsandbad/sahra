import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import 'details_common.dart';

class MovieDetailsScreen extends StatefulWidget {
  final MediaItem item;
  const MovieDetailsScreen({super.key, required this.item});

  @override
  State<MovieDetailsScreen> createState() => _MovieDetailsScreenState();
}

class _MovieDetailsScreenState extends State<MovieDetailsScreen> {
  final app = AppState.instance;
  Map<String, dynamic>? _details;
  TmdbInfo? _tmdb;
  List<MediaItem> _related = const [];
  bool _loading = true;
  late bool _fav = app.catalog.isFavorite(MediaKind.movie, widget.item.id);

  Map<String, dynamic> get _info =>
      _details?['info'] is Map ? Map<String, dynamic>.from(_details!['info'] as Map) : const {};

  @override
  void initState() {
    super.initState();
    _details = app.catalog.cachedDetails('vod:${widget.item.id}');
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _details = await app.catalog
          .details('vod:${widget.item.id}', () => app.api.vodInfo(widget.item.id));
    } catch (_) {}
    if (!mounted) return;
    setState(() => _loading = false);

    final tmdb = await app.tmdb.fetch(
      type: 'movie',
      cacheKey: 'movie:${widget.item.id}',
      tmdbId: toStr(_info['tmdb_id']) ?? widget.item.tmdb,
      title: toStr(_info['o_name']) ?? widget.item.name,
      year: widget.item.year,
      language: app.locale.languageCode,
    );
    if (!mounted || tmdb == null) return;
    setState(() {
      _tmdb = tmdb;
      _related = app.tmdb.inLibrary(tmdb.related, MediaKind.movie)
          .where((m) => m.id != widget.item.id)
          .toList();
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final info = _info;

    final runtime = _tmdb?.runtime ?? ((toInt(info['duration_secs']) ?? 0) ~/ 60);
    final genre = (_tmdb?.genres.isNotEmpty ?? false)
        ? _tmdb!.genres.take(3).join(' / ')
        : toStr(info['genre']);
    final rating = _tmdb?.vote ?? (it.rating > 0 ? it.rating : toDouble(info['rating']));
    final meta = <String>[
      if (rating > 0) '★ ${rating.toStringAsFixed(1)}',
      if (it.year != null) it.year!,
      if (formatRuntime(s, runtime).isNotEmpty) formatRuntime(s, runtime),
      if (genre != null) genre,
    ];
    final backdrop = _tmdb?.backdrop ??
        firstStr(info['backdrop_path']) ??
        toStr(info['cover_big']) ??
        toStr(info['movie_image']) ??
        it.image;

    return Scaffold(
      body: ValueListenableBuilder<int>(
        valueListenable: app.progressTick,
        builder: (context, _, __) {
          final saved = app.progress.get(movieKey(it.id));
          final canResume = saved != null && !saved.watched && saved.positionMs > 30000;
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: DetailHeader(
                  title: it.title,
                  backdrop: backdrop,
                  logo: _tmdb?.logo,
                  meta: meta,
                  plot: _tmdb?.overview ?? toStr(info['plot']) ?? toStr(info['description']),
                  actions: [
                    PlayButton(
                      label: canResume ? s.resume : s.play,
                      progress: canResume ? saved!.fraction : null,
                      onPressed: () => playMovie(context, it, _details),
                    ),
                    if (canResume)
                      SecondaryButton(
                        icon: Icons.replay_rounded,
                        label: s.startOver,
                        onPressed: () => playMovie(context, it, _details, fromStart: true),
                      ),
                    SecondaryButton(
                      icon: _fav ? Icons.check_rounded : Icons.add_rounded,
                      label: _fav ? s.removeFav : s.addFav,
                      onPressed: () => setState(
                          () => _fav = app.catalog.toggleFavorite(MediaKind.movie, it.id)),
                    ),
                  ],
                  below: canResume
                      ? Text(s.minutesLeft(saved!.minutesLeft),
                          style: const TextStyle(color: Colors.white70))
                      : null,
                ),
              ),
              if (_loading && _details == null)
                SliverToBoxAdapter(child: LoadState(loading: true, onRetry: _load)),
              SliverToBoxAdapter(
                child: CastSection(
                  cast: _tmdb?.cast ?? const [],
                  fallback: toStr(info['cast']) ?? toStr(info['actors']),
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
