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
import '../widgets/rating_dialog.dart';
import '../widgets/ui_kit.dart';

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
  bool _tmdbLoading = true;
  late final List<MediaItem> _versions = _findVersions();
  // Default to the copy the user opened (progress, My List and provider
  // details all refer to it); another copy is an explicit chip choice.
  late MediaItem _selected =
      _versions.where((v) => v.id == widget.item.id).firstOrNull ?? widget.item;
  bool _loadFailed = false;

  /// Other copies of the same movie (4K / FHD / HD / SD), best first.
  List<MediaItem> _findVersions() {
    final it = widget.item;
    final same = app.catalog
        .search(it.title, limit: 60, kind: MediaKind.movie)
        .where((m) => m.dedupeKey == it.dedupeKey)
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
    // Catalog fallback up front so More Like This never waits on TMDB.
    _related = catalogRelated(widget.item,
        genreHint: toStr(_info['genre']) ?? widget.item.genre);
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
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      _details = await app.catalog
          .details('vod:${widget.item.id}', () => app.api.vodInfo(widget.item.id));
    } catch (_) {
      // No cached copy to fall back on: surface a retry instead of a
      // silently half-empty page.
      if (_details == null) _loadFailed = true;
    }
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
    if (!mounted) return;
    setState(() {
      _tmdbLoading = false;
      if (tmdb != null) {
        _tmdb = tmdb;
        _related = mergeRelated(
          app.tmdb
              .inLibrary(tmdb.related, MediaKind.movie)
              .where((m) => m.id != widget.item.id)
              .toList(),
          _related,
        );
      }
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

  void _toggleWatched(ProgressEntry? saved) {
    final it = widget.item;
    if (saved == null) {
      app.progress.save(ProgressEntry(
        key: movieKey(it.id),
        kind: 'movie',
        itemId: it.id,
        title: it.title,
        image: it.image,
        ext: it.ext,
        positionMs: 1,
        durationMs: 1,
        watched: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    } else {
      app.progress.setWatched(saved.key, !saved.watched);
    }
    app.bumpProgress();
  }

  Future<void> _rate() async {
    final rating = await showRatingDialog(context, widget.item.title);
    if (rating == null || !mounted) return;
    await app.trakt.rate(
      show: false,
      tmdb: toStr(_info['tmdb_id']) ?? widget.item.tmdb,
      title: widget.item.title,
      year: widget.item.year,
      rating: rating,
    );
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
    final meta = <MetaItem>[
      if (rating > 0) MetaItem.rating(rating, votes: _tmdb?.voteCount),
      if (it.year != null) MetaItem.text(it.year!),
      if (_tmdb?.certification != null) MetaItem.badge(_tmdb!.certification!),
      if (formatRuntime(s, runtime).isNotEmpty) MetaItem.text(formatRuntime(s, runtime)),
      MetaItem.badge(qualityLabel(_selected.quality)),
      if (_tmdb?.originalLanguage != null)
        MetaItem.badge(_tmdb!.originalLanguage!.toUpperCase()),
      if (genre != null) MetaItem.text(genre),
    ];
    final tokensById = {for (final v in _versions) v.id: versionTokens(v)};
    final plot = _tmdb?.overview ?? toStr(info['plot']) ?? toStr(info['description']);
    final backdrop = firstStr(info['backdrop_path']) ?? toStr(info['cover_big']) ?? toStr(info['movie_image']);
    final poster = _tmdb?.poster ?? it.image ?? toStr(info['movie_image']);

    // Wide windows show the first few titles like this one in the header,
    // so the row below starts after them instead of repeating them.
    final similar = MediaQuery.sizeOf(context).width >= DetailHeader.sideMinWidth &&
            _related.length >= SimilarPanel.count
        ? _related.take(SimilarPanel.count).toList()
        : const <MediaItem>[];
    final rest = similar.isEmpty ? _related : _related.skip(similar.length).toList();
    // The header already shows a plot that fits; About repeats only a long one.
    final aboutPlot = plot != null && DetailHeader.plotFits(context, plot) ? null : plot;

    final savedNow = app.progress.get(movieKey(it.id));
    final resumableNow =
        savedNow != null && !savedNow.watched && savedNow.positionMs > 30000;
    return DetailScaffold(
      controller: _sc,
      stickyTitle: it.title,
      stickyLogo: _tmdb?.logo,
      stickyPlayLabel: resumableNow ? s.resume : s.play,
      onStickyPlay: () => _playWith(() => _selected.id == it.id
          ? playMovie(context, it, _details, ask: false)
          : playMovie(context, _selected, null)),
      stickyFav: _fav,
      onStickyFav: () =>
          setState(() => _fav = app.toggleMyList(MediaKind.movie, it.id)),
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
                  tagline: _tmdb?.tagline,
                  plot: plot,
                  side: similar.isEmpty ? null : SimilarPanel(items: similar),
                  actions: [
                    PlayButton(
                      label: canResume ? s.resume : s.play,
                      progress: canResume ? saved.fraction : null,
                      onPressed: () => _playWith(() => _selected.id == it.id
                          ? playMovie(context, it, _details, ask: false)
                          : playMovie(context, _selected, null)),
                    ),
                    CircleActionButton(
                      icon: _fav ? Icons.check_rounded : Icons.add_rounded,
                      label: s.addFav,
                      active: _fav,
                      onPressed: () => setState(
                          () => _fav = app.toggleMyList(MediaKind.movie, it.id)),
                    ),
                    CircleActionButton(
                      icon: (saved?.watched ?? false)
                          ? Icons.check_circle_rounded
                          : Icons.visibility_outlined,
                      label: s.ar ? 'شاهدته' : 'Watched',
                      active: saved?.watched ?? false,
                      onPressed: () => _toggleWatched(saved),
                    ),
                    if (app.trakt.connected)
                      CircleActionButton(
                        icon: Icons.star_border_rounded,
                        label: s.ar ? 'قيّم' : 'Rate',
                        onPressed: _rate,
                      ),
                    if (toStr(info['youtube_trailer']) case final yt?)
                      CircleActionButton(
                        icon: Icons.smart_display_rounded,
                        label: s.ar ? 'الإعلان' : 'Trailer',
                        onPressed: () => launchUrl(Uri.parse(yt.startsWith('http') ? yt : 'https://www.youtube.com/watch?v=$yt'),
                            mode: LaunchMode.externalApplication),
                      ),
                  ],
                  below: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_versions.length > 1)
                        Wrap(spacing: 8, runSpacing: 8, children: [
                          for (final v in _versions)
                            Tooltip(
                              message: tokensById[v.id]!.isEmpty
                                  ? qualityLabel(v.quality)
                                  : '${qualityLabel(v.quality)} · ${tokensById[v.id]!}',
                              child: ChoiceChip(
                                label: Column(mainAxisSize: MainAxisSize.min, children: [
                                  Text(qualityLabel(v.quality),
                                      style: const TextStyle(fontWeight: FontWeight.w700)),
                                  if (tokensById[v.id]!.isNotEmpty)
                                    Text(tokensById[v.id]!,
                                        style: TextStyle(fontSize: 10.5, color: kMuted)),
                                ]),
                                selected: v.id == _selected.id,
                                showCheckmark: false,
                                onSelected: (_) => setState(() => _selected = v),
                              ),
                            ),
                        ]),
                      if (canResume)
                        Row(mainAxisSize: MainAxisSize.min, children: [
                          Text(s.minutesLeft(saved.minutesLeft),
                              style: TextStyle(color: kMuted)),
                          const SizedBox(width: 6),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                                foregroundColor: kText.withValues(alpha: 0.85),
                                padding: const EdgeInsets.symmetric(horizontal: 6),
                                minimumSize: const Size(0, 36)),
                            onPressed: () =>
                                _playWith(() => playMovie(context, it, _details, fromStart: true)),
                            icon: const Icon(Icons.replay_rounded, size: 17),
                            label: Text(s.startOver),
                          ),
                        ]),
                    ],
                  ),
                ),
              ),
              if ((_loading && _details == null) || _loadFailed)
                SliverToBoxAdapter(child: LoadState(loading: _loading, onRetry: _load)),
              SliverToBoxAdapter(
                child: CastSection(
                  cast: _tmdb?.cast ?? const [],
                  fallback: toStr(info['cast']) ?? toStr(info['actors']),
                  loading: _tmdbLoading,
                ),
              ),
              SliverToBoxAdapter(
                child: AboutSection(
                  title: s.ar ? 'عن الفيلم' : 'About this movie',
                  synopsis: aboutPlot,
                  facts: [
                    if (_tmdb?.director != null)
                      DetailFact(s.ar ? 'الإخراج' : 'Director', _tmdb!.director!),
                    if ((_tmdb?.genres.isNotEmpty ?? false))
                      DetailFact(s.ar ? 'النوع' : 'Genres', _tmdb!.genres.join(s.ar ? '، ' : ', ')),
                    if (languageLabel(_tmdb?.originalLanguage, ar: s.ar).isNotEmpty)
                      DetailFact(s.ar ? 'اللغة الأصلية' : 'Original language',
                          languageLabel(_tmdb?.originalLanguage, ar: s.ar)),
                    if (statusLabel(_tmdb?.status, ar: s.ar).isNotEmpty)
                      DetailFact(s.ar ? 'الحالة' : 'Status', statusLabel(_tmdb?.status, ar: s.ar)),
                    if (_tmdb?.releaseDate != null)
                      DetailFact(s.ar ? 'تاريخ الإصدار' : 'Release date', _tmdb!.releaseDate!),
                    if (formatRuntime(s, runtime).isNotEmpty)
                      DetailFact(s.ar ? 'المدة' : 'Runtime', formatRuntime(s, runtime)),
                    if (rating > 0)
                      DetailFact(
                          s.ar ? 'التقييم' : 'Rating',
                          _tmdb?.voteCount != null
                              ? '★ ${rating.toStringAsFixed(1)} (${formatVoteCount(_tmdb!.voteCount!)})'
                              : '★ ${rating.toStringAsFixed(1)}'),
                    if (_tmdb?.certification != null)
                      DetailFact(s.ar ? 'التصنيف العمري' : 'Certification', _tmdb!.certification!),
                    if (_tmdb?.originalTitle != null && _tmdb!.originalTitle != it.title)
                      DetailFact(s.ar ? 'العنوان الأصلي' : 'Original title', _tmdb!.originalTitle!),
                  ],
                ),
              ),
              SliverToBoxAdapter(child: MoreLikeThis(items: rest, loading: _tmdbLoading)),
              const SliverToBoxAdapter(child: SizedBox(height: 60)),
            ],
          );
        },
      ),
    );
  }
}
