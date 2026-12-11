import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import 'details_common.dart';
import '../widgets/stream_preview.dart';
import '../widgets/smooth_scroll.dart';

class MovieDetailsScreen extends StatefulWidget {
  final MediaItem item;
  const MovieDetailsScreen({super.key, required this.item});

  @override
  State<MovieDetailsScreen> createState() => _MovieDetailsScreenState();
}

class _MovieDetailsScreenState extends State<MovieDetailsScreen> {
  final _sc = SmoothScrollController();
  @override
  void dispose() {
    _preview.dispose();
    app.traktTick.removeListener(_onTraktChanged);
    _sc.dispose();
    super.dispose();
  }

  final app = AppState.instance;
  late final _preview = DetailPreview(isCurrent: () => mounted && (ModalRoute.of(context)?.isCurrent ?? false));
  Map<String, dynamic>? _details;
  TmdbInfo? _tmdb;
  List<MediaItem> _related = const [];
  bool _loading = true;
  late final List<MediaItem> _versions = _findVersions();
  late MediaItem _selected = _versions.isNotEmpty ? _versions.first : widget.item;

  /// Other copies of the same movie (4K / FHD / HD / SD), best first.
  List<MediaItem> _findVersions() {
    final it = widget.item;
    final same = app.catalog
        .search(it.title, limit: 60)
        .where((m) => m.kind == MediaKind.movie && m.dedupeKey == it.dedupeKey)
        .toList();
    if (!same.any((m) => m.id == it.id)) same.add(it);
    same.sort((a, b) => b.quality.compareTo(a.quality));
    return same;
  }
  late bool _fav = app.catalog.isFavorite(MediaKind.movie, widget.item.id);

  Map<String, dynamic> get _info =>
      _details?['info'] is Map ? Map<String, dynamic>.from(_details!['info'] as Map) : const {};

  @override
  void initState() {
    super.initState();
    app.traktTick.addListener(_onTraktChanged);
    _details = app.catalog.cachedDetails('vod:${widget.item.id}');
    _onTraktChanged();
    _load();
  }

  void _onTraktChanged() {
    if (!mounted) return;
    if (app.importTraktMovie(widget.item, toStr(_info['tmdb_id']) ?? widget.item.tmdb)) {
      app.bumpProgress();
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _details = await app.catalog
          .details('vod:${widget.item.id}', () => app.api.vodInfo(widget.item.id));
    } catch (_) {}
    if (!mounted) return;
    _onTraktChanged();
    setState(() => _loading = false);
    _schedulePreview();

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

  void _schedulePreview() {
    final data = _details?['movie_data'] is Map ? Map<String, dynamic>.from(_details!['movie_data'] as Map) : null;
    final ext = toStr(data?['container_extension']) ?? widget.item.ext ?? 'mp4';
    final runtime = (toInt(_info['duration_secs']) ?? 0) ~/ 60;
    _preview.schedule(app.api.movieUrl(widget.item.id, ext), previewStart(runtime > 0 ? runtime : null),
        allowed: app.titlePreviewAllowed);
  }

  Future<void> _playWith(Future<void> Function() play) async {
    await _preview.stopBeforePlay(app.maxConnections());
    if (!mounted) return;
    await play();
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
    final rawRating = _tmdb?.vote ?? (it.hasRating ? it.rating : toDouble(info['rating']));
    final rating = (rawRating > 0 && rawRating < 10) ? rawRating : 0.0;
    final meta = <String>[
      if (rating > 0) '★ ${rating.toStringAsFixed(1)}',
      if (it.year != null) it.year!,
      if (formatRuntime(s, runtime).isNotEmpty) formatRuntime(s, runtime),
      if (genre != null) genre,
    ];
    final backdrop = firstStr(info['backdrop_path']) ?? toStr(info['cover_big']) ?? toStr(info['movie_image']);
    final poster = _tmdb?.poster ?? it.image ?? toStr(info['movie_image']);

    return DetailScaffold(
      body: ValueListenableBuilder<int>(
        valueListenable: app.progressTick,
        builder: (context, _, __) {
          final saved = app.progress.get(movieKey(it.id));
          final canResume = saved != null && !saved.watched && saved.positionMs > 30000;
          return CustomScrollView(
      controller: _sc,
            slivers: [
              SliverToBoxAdapter(
                child: DetailHeader(
                  title: it.title,
                  backdrop: backdrop,
                  hd: _tmdb?.backdrop,
                  poster: poster,
                  logo: _tmdb?.logo,
                  video: HeaderPreviewVideo(preview: _preview.player),
                  meta: meta,
                  plot: _tmdb?.overview ?? toStr(info['plot']) ?? toStr(info['description']),
                  actions: [
                    PlayButton(
                      label: canResume ? s.resume : s.play,
                      progress: canResume ? saved!.fraction : null,
                      onPressed: () => _playWith(() => _selected.id == it.id
                          ? playMovie(context, it, _details, ask: false)
                          : playMovie(context, _selected, null)),
                    ),
                    if (canResume)
                      SecondaryButton(
                        icon: Icons.replay_rounded,
                        label: s.startOver,
                        onPressed: () => _playWith(() => playMovie(context, it, _details, fromStart: true)),
                      ),
                    if (saved?.watched ?? false)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          const Icon(Icons.check_circle_rounded, color: Colors.greenAccent, size: 19),
                          const SizedBox(width: 6),
                          Text(s.ar ? 'تمت المشاهدة' : 'Watched'),
                        ]),
                      ),
                    if (toStr(info['youtube_trailer']) case final yt?)
                      SecondaryButton(
                        icon: Icons.smart_display_rounded,
                        label: s.ar ? 'الإعلان' : 'Trailer',
                        onPressed: () => launchUrl(Uri.parse(yt.startsWith('http') ? yt : 'https://www.youtube.com/watch?v=$yt'),
                            mode: LaunchMode.externalApplication),
                      ),
                    SecondaryButton(
                      icon: _fav ? Icons.check_rounded : Icons.add_rounded,
                      label: _fav ? s.removeFav : s.addFav,
                      onPressed: () => setState(
                          () => _fav = app.toggleMyList(MediaKind.movie, it.id)),
                    ),
                  ],
                  below: _versions.length > 1
                      ? Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final v in _versions)
                            ChoiceChip(
                              label: Text(qualityLabel(v.quality)),
                              selected: v.id == _selected.id,
                              showCheckmark: false,
                              onSelected: (_) => setState(() => _selected = v),
                            ),
                        ])
                      : canResume
                      ? Text(s.minutesLeft(saved!.minutesLeft),
                          style: TextStyle(color: kMuted))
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
