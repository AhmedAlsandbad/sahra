import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../data/xtream_api.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/dominant_color.dart';
import '../widgets/ui_kit.dart';
import 'details_common.dart';
import '../widgets/stream_preview.dart';
import '../widgets/smooth_scroll.dart';
import '../../core/bidi.dart';

class SeriesDetailsScreen extends StatefulWidget {
  final MediaItem item;
  SeriesDetailsScreen({super.key, required this.item});

  @override
  State<SeriesDetailsScreen> createState() => _SeriesDetailsScreenState();
}

class _SeriesDetailsScreenState extends State<SeriesDetailsScreen> {
  final _sc = SmoothScrollController();
  final _epSearchCtrl = TextEditingController();
  final _episodesHeaderKey = GlobalKey();
  String _epQuery = '';
  bool _autoScrolled = false;
  bool _autoScrolling = false;
  bool _userScrolled = false;

  static const _rowExtent = 142.0;

  void _onScroll() {
    if (!_autoScrolling && _sc.hasClients && _sc.offset > 80) _userScrolled = true;
  }

  @override
  void dispose() {
    _preview.dispose();
    app.traktTick.removeListener(_onTraktChanged);
    _sc.removeListener(_onScroll);
    _sc.dispose();
    _epSearchCtrl.dispose();
    super.dispose();
  }

  final app = AppState.instance;
  late final _preview = DetailPreview(isCurrent: () => mounted && (ModalRoute.of(context)?.isCurrent ?? false));
  Map<String, dynamic>? _details;
  List<EpisodeInfo> _episodes = const [];
  // Derived episode lookups, rebuilt in [_apply] when episodes load, so the
  // grid builder and season picker don't rescan [_episodes] per tile/build.
  Map<int, int> _episodeIndex = const {};
  Map<int, List<EpisodeInfo>> _bySeason = const {};
  List<int> _seasons = const [];
  TmdbInfo? _tmdb;
  List<MediaItem> _related = const [];
  bool _loading = true;
  bool _tmdbLoading = true;
  bool _loadFailed = false;
  SeriesLoadFailure? _loadIssue;
  PeerResult? _elsewhere;
  int? _season;
  final Map<int, Map<int, ({String? still, String? name, String? overview})>> _stills = {};

  Future<void> _loadStills(int? season) async {
    final t = _tmdb;
    if (t == null || season == null || _stills.containsKey(season)) return;
    _stills[season] = const {};
    final m = await app.tmdb.season(t.id, season, app.locale.languageCode);
    if (mounted && m.isNotEmpty) setState(() => _stills[season] = m);
  }
  late bool _fav = app.catalog.isFavorite(MediaKind.series, widget.item.id);

  /// Other copies of the same show in this playlist (4K / FHD / HD...),
  /// best first. Each copy has its own episodes and progress, so picking
  /// one opens its page in place of this one.
  late final List<MediaItem> _versions = () {
    final it = widget.item;
    final same = app.catalog
        .search(it.title, limit: 60, kind: MediaKind.series)
        .where((m) => m.dedupeKey == it.dedupeKey)
        .toList();
    if (!same.any((m) => m.id == it.id)) same.add(it);
    same.sort((a, b) => b.quality.compareTo(a.quality));
    return same;
  }();

  void _switchVersion(MediaItem v) {
    if (v.id == widget.item.id) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      pageBuilder: (_, __, ___) => SeriesDetailsScreen(item: v),
      transitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    ));
  }

  Map<String, dynamic> get _info =>
      _details?['info'] is Map ? Map<String, dynamic>.from(_details!['info'] as Map) : {};

  @override
  void initState() {
    super.initState();
    _sc.addListener(_onScroll);
    app.traktTick.addListener(_onTraktChanged);
    final cached = app.catalog.cachedDetails('series:${widget.item.id}');
    if (cached != null) _apply(cached);
    _related = catalogRelated(widget.item, genreHint: widget.item.genre);
    _load();
  }

  void _onTraktChanged() {
    if (!mounted) return;
    final releaseYear = extractYear(toStr(_info['releaseDate']) ??
        toStr(_info['release_date']) ?? toStr(_info['year']));
    if (app.importTraktEpisodes(widget.item, showTmdbFrom(_details, widget.item), _episodes,
            releaseYear: releaseYear) > 0) {
      app.bumpProgress();
    }
  }

  void _apply(Map<String, dynamic> d) {
    _details = d;
    _episodes = parseEpisodes(d);
    _episodeIndex = {
      for (var i = 0; i < _episodes.length; i++) _episodes[i].id: i,
    };
    final bySeason = <int, List<EpisodeInfo>>{};
    for (final e in _episodes) {
      (bySeason[e.season] ??= []).add(e);
    }
    _bySeason = bySeason;
    _seasons = bySeason.keys.toList()..sort();
    app.progress.setSeriesTotal(widget.item.id, _episodes.length);
    _onTraktChanged();
    if (_episodes.isNotEmpty && (_season == null || !_episodes.any((e) => e.season == _season))) {
      _season = _episodes[nextEpisodeIndex(widget.item.id, _episodes)].season;
    }
  }

  /// Once, after layout: bring the next unwatched episode into view on wide
  /// (row) layouts, unless the user has already scrolled themselves.
  void _maybeAutoScroll(int indexInSeason) {
    if (_userScrolled || !_sc.hasClients || indexInSeason < 2) return;
    final ctx = _episodesHeaderKey.currentContext;
    final box = ctx?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final headerTop = _sc.offset + box.localToGlobal(Offset.zero).dy;
    final target = (headerTop + box.size.height + indexInSeason * _rowExtent - 150)
        .clamp(0.0, _sc.position.maxScrollExtent);
    if ((target - _sc.offset).abs() < 40) return;
    _autoScrolling = true;
    _sc.animateTo(target, duration: const Duration(milliseconds: 650), curve: Curves.easeOutCubic)
        .whenComplete(() => _autoScrolling = false);
  }

  String _loadFailureMessage(S s) => switch (_loadIssue) {
    SeriesLoadFailure.timeout => s.ar ? 'المزود تأخر في الرد. جرّب مرة تانية.' : 'The provider took too long to respond. Try again.',
    SeriesLoadFailure.network => s.ar ? 'تعذّر الاتصال بالمزود. تحقق من الاتصال وحاول مجددًا.' : 'Could not connect to the provider. Check your connection and try again.',
    SeriesLoadFailure.invalidResponse => s.ar ? 'المزود رجّع بيانات حلقات غير صالحة لهذا المسلسل.' : 'The provider returned invalid episode data for this show.',
    SeriesLoadFailure.server => s.ar ? 'المزود رفض طلب الحلقات أو رجّع خطأ. حاول مجددًا.' : 'The provider rejected the episode request or returned an error. Try again.',
    _ => s.ar ? 'تعذّر تحميل الحلقات من المزود.' : 'Could not load episodes from the provider.',
  };

  Future<void> _load() async {
    setState(() { _loading = true; _loadFailed = false; _loadIssue = null; _elsewhere = null; });
    // Panels often fail one request under load: one quiet retry before
    // showing an error.
    Future<Map<String, dynamic>> fetch() async {
      try {
        return await app.api.seriesInfo(widget.item.id);
      } catch (error) {
        final kind = classifySeriesLoadFailure(error);
        if (kind == SeriesLoadFailure.invalidResponse) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        return app.api.seriesInfo(widget.item.id);
      }
    }
    try {
      final d = await app.catalog
          .details('series:${widget.item.id}', fetch,
              maxAge: const Duration(hours: 6),
              cacheUsable: (cached) => parseEpisodes(cached).isNotEmpty);
      if (!mounted) return;
      _apply(d);
    } catch (error) {
      _loadFailed = true;
      _loadIssue = classifySeriesLoadFailure(error);
    }
    if (_episodes.isEmpty && mounted) {
      // This copy failed: another copy of the same show in this playlist
      // (often a different quality) usually loads.
      final alt = await firstLoadableCopy(_versions, widget.item.id, (v) async {
        final d = await app.catalog.details('series:${v.id}', () => app.api.seriesInfo(v.id),
            maxAge: const Duration(hours: 6),
            cacheUsable: (cached) => parseEpisodes(cached).isNotEmpty);
        return parseEpisodes(d).isNotEmpty;
      });
      if (alt != null && mounted) {
        final s = S.of(context);
        final label = versionChipLabel(_versions, alt);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(s.ar
                ? 'النسخة دي ماحمّلتش الحلقات، فتحت نسخة $label'
                : "This copy's episodes didn't load, so the $label copy is open")));
        _switchVersion(alt);
        return;
      }
    }
    if (_episodes.isEmpty) _elsewhere = app.sameTitleElsewhere(widget.item);
    if (!mounted) return;
    setState(() => _loading = false);
    _schedulePreview();

    final tmdb = await app.tmdb.fetch(
      type: 'tv',
      cacheKey: 'series:${widget.item.id}',
      tmdbId: showTmdbFrom(_details, widget.item),
      title: widget.item.name,
      year: widget.item.year,
      language: app.locale.languageCode,
    );
    if (!mounted) return;
    setState(() {
      _tmdbLoading = false;
      if (tmdb != null) {
        _tmdb = tmdb;
        Future.microtask(() => _loadStills(_season));
        _related = mergeRelated(
          app.tmdb
              .inLibrary(tmdb.related, MediaKind.series)
              .where((m) => m.id != widget.item.id)
              .toList(),
          _related,
        );
      }
    });
  }

  /// Silent preview from the first episode (no spoilers past the pilot).
  void _schedulePreview() {
    if (_episodes.isEmpty) return;
    final first = _episodes.reduce((a, b) =>
        (a.season < b.season || (a.season == b.season && a.number <= b.number)) ? a : b);
    final minutes = (first.durationSecs ?? 0) ~/ 60;
    _preview.schedule(app.api.episodeUrl(first.id, first.ext), previewStart(minutes > 0 ? minutes : null),
        allowed: app.titlePreviewAllowed);
  }

  Future<void> _play(int index, {bool fromStart = false, bool ask = true}) async {
    await _preview.stopBeforePlay(app.maxConnections());
    if (!mounted) return;
    await playEpisode(
      context,
      show: widget.item,
      details: _details,
      episodes: _episodes,
      index: index,
      fromStart: fromStart,
      ask: ask,
    );
  }

  void _setWatched(EpisodeInfo e, bool watched) {
    final it = widget.item;
    final p = app.progress.get(episodeKey(e.id));
    if (p == null) {
      if (!watched) return;
      app.progress.save(ProgressEntry(
        key: episodeKey(e.id),
        kind: 'episode',
        itemId: e.id,
        seriesId: it.id,
        season: e.season,
        episode: e.number,
        title: it.title,
        subtitle: 'S${e.season}:E${e.number}',
        image: e.image ?? it.image,
        ext: e.ext,
        positionMs: 1,
        durationMs: 1,
        watched: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
    } else {
      app.progress.setWatched(p.key, watched);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final side = compact ? 18.0 : 40.0;
    final info = _info;
    final seasons = _seasons;
    final wide = MediaQuery.sizeOf(context).width >= 760;

    final genre = (_tmdb?.genres.isNotEmpty ?? false)
        ? _tmdb!.genres.take(3).join(' / ')
        : (toStr(info['genre']) ?? it.genre);
    final rating = _tmdb?.vote ?? (it.hasRating ? it.rating : 0.0);
    final meta = <MetaItem>[
      if (rating > 0) MetaItem.rating(rating, votes: _tmdb?.voteCount),
      if (it.year != null) MetaItem.text(it.year!),
      if (_tmdb?.certification != null) MetaItem.badge(_tmdb!.certification!),
      if (seasons.isNotEmpty)
        MetaItem.text(s.ar ? '${seasons.length} مواسم' : '${seasons.length} seasons'),
      if (formatRuntime(s, _tmdb?.episodeRuntime).isNotEmpty)
        MetaItem.text('${formatRuntime(s, _tmdb?.episodeRuntime)}${s.ar ? '/حلقة' : '/ep'}'),
      if (_tmdb?.originalLanguage != null)
        MetaItem.badge(_tmdb!.originalLanguage!.toUpperCase()),
      if (genre != null) MetaItem.text(genre),
    ];
    final backdrop = firstStr(info['backdrop_path']) ?? it.backdrop;
    final poster = _tmdb?.poster ?? it.image ?? toStr(info['cover']);

    return DetailScaffold(
      controller: _sc,
      stickyTitle: it.title,
      stickyLogo: _tmdb?.logo,
      stickyPlayLabel: s.play,
      onStickyPlay: _episodes.isEmpty
          ? null
          : () => _play(nextEpisodeIndex(it.id, _episodes), ask: false),
      stickyFav: _fav,
      onStickyFav: () =>
          setState(() => _fav = app.toggleMyList(MediaKind.series, it.id)),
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
          final epsAll = _bySeason[_season] ?? const <EpisodeInfo>[];
          final q = normalizeForSearch(_epQuery.trim());
          final eps = q.isEmpty
              ? epsAll
              : epsAll.where((e) =>
                  '${e.number}'.contains(_epQuery.trim()) ||
                  normalizeForSearch(episodeTitle(e.title, e.number, s.ar)).contains(q) ||
                  normalizeForSearch(_stills[_season]?[e.number]?.name ?? '').contains(q)).toList();
          // Providers often reuse the show poster for every episode: detect it
          // and show clean numbered tiles instead of the same image 13 times.
          final repetitive = epsAll.length > 2 && epsAll.map((e) => e.image).toSet().length <= 1;
          // Per-season watched counts in one pass over all episodes, instead
          // of rescanning the full list for every season pill.
          final seasonDone = <int, int>{};
          var watchedCount = 0;
          for (final e in _episodes) {
            if (progress[e.id]?.watched ?? false) {
              watchedCount++;
              seasonDone[e.season] = (seasonDone[e.season] ?? 0) + 1;
            }
          }
          String seasonLabel(int n) {
            final total = _bySeason[n]?.length ?? 0;
            final done = seasonDone[n] ?? 0;
            if (done == 0) return '${s.season} $n';
            if (done == total) return '${s.season} $n · ✓';
            // LTR-isolate the count so RTL ordering stays "Season 2 · 3/10".
            return '${s.season} $n · \u2066$done/$total\u2069';
          }
          if (wide && !_autoScrolled && started && next != null && next.season == _season && q.isEmpty) {
            _autoScrolled = true;
            final idxInSeason = epsAll.indexWhere((e) => e.id == next.id);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _maybeAutoScroll(idxInSeason);
            });
          }

          // Wide windows show the first few titles like this one in the
          // header, so the row below starts after them.
          final similar = MediaQuery.sizeOf(context).width >= DetailHeader.sideMinWidth &&
                  _related.length >= SimilarPanel.count
              ? _related.take(SimilarPanel.count).toList()
              : const <MediaItem>[];
          final rest = similar.isEmpty ? _related : _related.skip(similar.length).toList();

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
                  plot: _tmdb?.overview ?? toStr(info['plot']) ?? it.plot,
                  side: similar.isEmpty ? null : SimilarPanel(items: similar),
                  actions: [
                    PlayButton(
                      label: label,
                      progress: resumable ? nextProg.fraction : null,
                      onPressed: next == null ? null : () => _play(nextIdx, ask: false),
                    ),
                    if (resumable)
                      SecondaryButton(
                        icon: Icons.replay_rounded,
                        label: s.startOver,
                        onPressed: () => _play(nextIdx, fromStart: true),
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
                          () => _fav = app.toggleMyList(MediaKind.series, it.id)),
                    ),
                  ],
                  below: (started || _versions.length > 1)
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_versions.length > 1)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 8),
                                child: Wrap(spacing: 8, runSpacing: 8, children: [
                                  for (final v in _versions)
                                    ChoiceChip(
                                      label: Text(versionChipLabel(_versions, v),
                                          style: const TextStyle(fontWeight: FontWeight.w700)),
                                      tooltip: v.title,
                                      selected: v.id == it.id,
                                      showCheckmark: false,
                                      onSelected: (_) => _switchVersion(v),
                                    ),
                                ]),
                              ),
                            if (started)
                              _SeriesProgressSummary(
                                watched: watchedCount,
                                total: _episodes.length,
                                nextTitle: next == null
                                    ? null
                                    : '${s.se(next.season, next.number)} · ${episodeTitle(next.title, next.number, s.ar)}',
                              ),
                          ],
                        )
                      : null,
                ),
              ),

              // ---- Episodes header + season picker
              SliverToBoxAdapter(
                child: Padding(
                  key: _episodesHeaderKey,
                  padding: EdgeInsets.fromLTRB(side, 20, side, 8),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Wrap(
                      spacing: Space.s,
                      runSpacing: Space.s,
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SectionHeader(title: s.ar ? 'الحلقات' : 'Episodes', count: _episodes.isEmpty ? null : _episodes.length),
                        if (_season != null && _episodes.isNotEmpty)
                          Builder(builder: (context) {
                            final inSeason = _bySeason[_season] ?? const <EpisodeInfo>[];
                            final allDone = inSeason.every((e) => progress[e.id]?.watched ?? false);
                            return TextButton.icon(
                              onPressed: () {
                                for (final e in inSeason) {
                                  _setWatched(e, !allDone);
                                }
                                app.bumpProgress();
                              },
                              icon: Icon(allDone ? Icons.remove_done_rounded : Icons.done_all_rounded, size: 18),
                              label: Text(allDone
                                  ? (s.ar ? 'إلغاء تعليم الموسم' : 'Unmark season')
                                  : (s.ar ? 'علّم الموسم كمتشاف' : 'Mark season watched')),
                            );
                          }),
                      ],
                    ),
                    if (seasons.isNotEmpty) ...[
                      const SizedBox(height: Space.m),
                      if (seasons.length > 6)
                        // Many seasons: a dropdown beats a long pill scroll.
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            decoration: BoxDecoration(
                              color: kSurface2,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: kStroke),
                            ),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<int>(
                                value: _season,
                                dropdownColor: kSurface2,
                                borderRadius: BorderRadius.circular(12),
                                style: TextStyle(color: kText, fontWeight: FontWeight.w600, fontSize: 14.5),
                                icon: Icon(Icons.keyboard_arrow_down_rounded, color: kMuted),
                                items: [
                                  for (final n in seasons)
                                    DropdownMenuItem(value: n, child: Text(seasonLabel(n))),
                                ],
                                onChanged: (n) {
                                  if (n == null) return;
                                  setState(() { _season = n; _epQuery = ''; _epSearchCtrl.clear(); });
                                  _loadStills(n);
                                },
                              ),
                            ),
                          ),
                        )
                      else
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(children: [
                            for (final n in seasons)
                              Padding(
                                padding: const EdgeInsetsDirectional.only(end: Space.s),
                                child: ChoiceChip(
                                  label: Text(seasonLabel(n)),
                                  selected: n == _season,
                                  showCheckmark: false,
                                  selectedColor: kText,
                                  backgroundColor: kSurface2,
                                  labelStyle: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: n == _season ? kBg : kText,
                                  ),
                                  side: BorderSide(color: n == _season ? kText : kStroke),
                                  onSelected: (_) {
                                    setState(() { _season = n; _epQuery = ''; _epSearchCtrl.clear(); });
                                    _loadStills(n);
                                  },
                                ),
                              ),
                          ]),
                        ),
                    ],
                    if (epsAll.length > 30) ...[
                      const SizedBox(height: Space.m),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: TextField(
                          controller: _epSearchCtrl,
                          onChanged: (v) => setState(() => _epQuery = v),
                          decoration: InputDecoration(
                            hintText: s.ar ? 'ابحث برقم أو اسم الحلقة' : 'Search by episode number or title',
                            prefixIcon: const Icon(Icons.search_rounded, size: 20),
                            suffixIcon: _epQuery.isEmpty
                                ? null
                                : IconButton(
                                    icon: const Icon(Icons.close_rounded, size: 18),
                                    onPressed: () => setState(() { _epQuery = ''; _epSearchCtrl.clear(); }),
                                  ),
                            filled: true,
                            fillColor: kSurface2,
                            isDense: true,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: kStroke),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide(color: kStroke),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ]),
                ),
              ),

              if (_episodes.isEmpty)
                SliverToBoxAdapter(
                  child: _loading
                      ? LoadState(loading: true, onRetry: _load)
                      : Padding(
                          padding: const EdgeInsets.all(40),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(_loadFailed
                                ? _loadFailureMessage(s)
                                : (s.ar ? 'المزود لم يرجع حلقات لهذا المسلسل.' : 'The provider returned no episodes for this series.'),
                              textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
                            const SizedBox(height: 12),
                            Wrap(spacing: 12, runSpacing: 10, alignment: WrapAlignment.center, children: [
                              if (_elsewhere case final r?)
                                FilledButton.icon(
                                  key: const ValueKey('series-open-elsewhere'),
                                  onPressed: () => app.openFromPlaylist(r, openItem),
                                  icon: const Icon(Icons.swap_horiz_rounded),
                                  label: Text(s.ar ? 'شوفه من ${r.account.name}' : 'Watch from ${r.account.name}'),
                                ),
                              OutlinedButton.icon(onPressed: _load, icon: const Icon(Icons.refresh_rounded),
                                label: Text(s.ar ? 'إعادة المحاولة' : 'Try again')),
                            ]),
                          ])),
                )
              else if (eps.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(40),
                    child: Text(
                      s.ar ? 'لا حلقات مطابقة لبحثك في هذا الموسم.' : 'No episodes in this season match your search.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted),
                    ),
                  ),
                )
              else if (wide)
                // Netflix-style rows on wide screens.
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, 8, side, 10),
                  sliver: SliverFixedExtentList.builder(
                    itemExtent: _SeriesDetailsScreenState._rowExtent,
                    itemCount: eps.length,
                    itemBuilder: (context, i) {
                      final e = eps[i];
                      final idx = _episodeIndex[e.id] ?? -1;
                      final tm = _stills[_season]?[e.number];
                      return RepaintBoundary(
                        child: _EpisodeRow(
                          ep: e,
                          still: tm?.still ?? (repetitive ? null : e.image),
                          tmdbName: tm?.name,
                          tmdbPlot: tm?.overview,
                          progress: progress[e.id],
                          isNext: idx == nextIdx && started,
                          onTap: () => _play(idx),
                          onToggleWatched: () {
                            _setWatched(e, !(progress[e.id]?.watched ?? false));
                            app.bumpProgress();
                          },
                        ),
                      );
                    },
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(side, 8, side, 10),
                  sliver: SliverGrid.builder(
                    gridDelegate: const _EpisodeGridDelegate(),
                    itemCount: eps.length,
                    itemBuilder: (context, i) {
                      final e = eps[i];
                      final idx = _episodeIndex[e.id] ?? -1;
                      final tm = _stills[_season]?[e.number];
                      return RepaintBoundary(
                        child: _EpisodeTile(
                          ep: e,
                          still: tm?.still ?? (repetitive ? null : e.image),
                          tmdbName: tm?.name,
                          tmdbPlot: tm?.overview,
                          tint: backdrop ?? it.image,
                          progress: progress[e.id],
                          isNext: idx == nextIdx && started,
                          onTap: () => _play(idx),
                          onToggleWatched: () {
                            _setWatched(e, !(progress[e.id]?.watched ?? false));
                            app.bumpProgress();
                          },
                        ),
                      );
                    },
                  ),
                ),

              SliverToBoxAdapter(
                child: CastSection(
                  cast: _tmdb?.cast ?? [],
                  fallback: toStr(info['cast']),
                  loading: _tmdbLoading,
                ),
              ),
              SliverToBoxAdapter(child: MoreLikeThis(items: rest, loading: _tmdbLoading)),
              SliverToBoxAdapter(child: SizedBox(height: 60)),
            ],
          );
        },
      ),
    );
  }
}

/// Netflix-style episode row for wide screens: number, 16:9 still, title,
/// runtime, three-line synopsis, watched toggle and progress.
class _EpisodeRow extends StatefulWidget {
  final EpisodeInfo ep;
  final String? still;
  final String? tmdbName;
  final String? tmdbPlot;
  final ProgressEntry? progress;
  final bool isNext;
  final VoidCallback onTap;
  final VoidCallback onToggleWatched;

  const _EpisodeRow({
    required this.ep,
    required this.still,
    required this.tmdbName,
    required this.tmdbPlot,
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
    final title = widget.tmdbName ?? episodeTitle(e.title, e.number, s.ar);
    final plot = widget.tmdbPlot ?? e.plot;
    final tint = Palette.current.glow;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _hover || widget.isNext ? kSurface2 : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.isNext ? kAccent.withValues(alpha: 0.55) : Colors.transparent,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(
                width: 42,
                child: Text('${e.number}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                        fontSize: 22,
                        color: widget.isNext ? kAccent : kMuted,
                        fontWeight: FontWeight.w700)),
              ),
              const SizedBox(width: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 190,
                  height: 107,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (widget.still != null)
                        Opacity(
                          opacity: watched ? 0.55 : 1,
                          child: NetImage(widget.still, decodeWidth: 220),
                        )
                      else
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [tint, Color.lerp(tint, mediaPalette.bg, 0.7)!],
                            ),
                          ),
                          child: Center(
                            child: Text('${e.number}',
                                style: TextStyle(
                                  fontSize: 44,
                                  fontWeight: FontWeight.w700,
                                  height: 1,
                                  color: Colors.white.withValues(alpha: 0.9),
                                )),
                          ),
                        ),
                      AnimatedOpacity(
                        opacity: _hover ? 1 : 0,
                        duration: const Duration(milliseconds: 150),
                        child: ColoredBox(
                          color: const Color(0x66000000),
                          child: Center(
                            child: Icon(Icons.play_circle_fill_rounded, size: 46, color: kOnMedia),
                          ),
                        ),
                      ),
                      if (frac > 0)
                        Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(frac)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: BidiText(title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: widget.isNext ? kAccent : kText)),
                        ),
                        if (widget.isNext) ...[
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: kAccent.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(s.nextEpisode,
                                style: TextStyle(
                                    color: kAccent, fontSize: 11.5, fontWeight: FontWeight.w700)),
                          ),
                        ],
                        const Spacer(),
                        if (mins != null && mins > 0)
                          Text(s.minutes(mins), style: TextStyle(color: kMuted, fontSize: 13)),
                        IconButton(
                          tooltip: watched
                              ? (s.ar ? 'مش متشافة' : 'Unwatched')
                              : (s.ar ? 'متشافة' : 'Watched'),
                          visualDensity: VisualDensity.compact,
                          onPressed: widget.onToggleWatched,
                          icon: Icon(
                            watched
                                ? Icons.check_circle_rounded
                                : Icons.check_circle_outline_rounded,
                            color: watched ? kAccent : kMuted,
                            size: 23,
                          ),
                        ),
                      ],
                    ),
                    if (plot != null && plot.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      BidiText(plot,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: kMuted, fontSize: 13.5, height: 1.5)),
                    ],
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


class _SeriesProgressSummary extends StatelessWidget {
  final int watched;
  final int total;
  final String? nextTitle;
  const _SeriesProgressSummary({required this.watched, required this.total, this.nextTitle});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final frac = total == 0 ? 0.0 : (watched / total).clamp(0.0, 1.0);
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: 380),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Text(s.watchedOf(watched, total),
                style: TextStyle(color: kText, fontWeight: FontWeight.w700)),
            Spacer(),
            Text('${(frac * 100).round()}%', style: TextStyle(color: kAccent, fontWeight: FontWeight.w700)),
          ]),
          SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: frac,
              minHeight: 5,
              color: kAccent,
              backgroundColor: kFg.withValues(alpha: 0.15),
            ),
          ),
          if (nextTitle != null) ...[
            SizedBox(height: 8),
            Text('${s.nextEpisode}: $nextTitle',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: kMuted, fontSize: 13.5)),
          ],
        ],
      ),
    );
  }
}


/// Episode tile: TMDB still when available, otherwise a clean numbered card
/// tinted with the show's artwork; progress, duration and synopsis.
class _EpisodeTile extends StatefulWidget {
  final EpisodeInfo ep;
  final String? still;
  final String? tmdbName;
  final String? tmdbPlot;
  final String? tint;
  final ProgressEntry? progress;
  final bool isNext;
  final VoidCallback onTap;
  final VoidCallback onToggleWatched;

  const _EpisodeTile({
    required this.ep,
    required this.still,
    required this.tmdbName,
    required this.tmdbPlot,
    required this.tint,
    required this.progress,
    required this.isNext,
    required this.onTap,
    required this.onToggleWatched,
  });

  @override
  State<_EpisodeTile> createState() => _EpisodeTileState();
}

class _EpisodeTileState extends State<_EpisodeTile> {
  bool _hover = false;
  Color? _tint;

  @override
  void initState() {
    super.initState();
    if (widget.still == null) {
      DominantColor.of(widget.tint).then((c) {
        if (mounted && c != null) setState(() => _tint = c);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final e = widget.ep;
    final p = widget.progress;
    final watched = p?.watched ?? false;
    final frac = watched ? 1.0 : (p == null || p.queued ? 0.0 : p.fraction);
    final mins = e.durationSecs != null ? (e.durationSecs! / 60).round() : null;
    final radius = BorderRadius.circular(14);
    final title = widget.tmdbName ?? episodeTitle(e.title, e.number, s.ar);
    final plot = widget.tmdbPlot ?? e.plot;
    final tint = _tint ?? Palette.current.glow;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _hover ? 1.03 : 1,
          duration: const Duration(milliseconds: 150),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: widget.isNext ? kAccent : (_hover ? kFg.withValues(alpha: 0.38) : kStroke),
                    width: widget.isNext ? 2 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: radius,
                  child: Stack(fit: StackFit.expand, children: [
                    if (widget.still != null)
                      NetImage(widget.still, decodeWidth: 330)
                    else
                      DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [tint, Color.lerp(tint, mediaPalette.bg, 0.7)!],
                          ),
                        ),
                        child: Center(
                          child: Text('${e.number}',
                              style: TextStyle(
                                fontSize: 64,
                                fontWeight: FontWeight.w700,
                                height: 1,
                                color: Colors.white.withValues(alpha: 0.9),
                              )),
                        ),
                      ),
                    AnimatedOpacity(
                      opacity: _hover ? 1 : 0,
                      duration: const Duration(milliseconds: 150),
                      child: ColoredBox(
                        color: Color(0x55000000),
                        child: Center(child: Icon(Icons.play_circle_fill_rounded, size: 54, color: kOnMedia)),
                      ),
                    ),
                    if (widget.still != null)
                      PositionedDirectional(
                        top: 8,
                        start: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(6)),
                          child: Text('${e.number}',
                              style: TextStyle(color: kOnMedia, fontWeight: FontWeight.w700, fontSize: 13)),
                        ),
                      ),
                    PositionedDirectional(
                      top: 2,
                      end: 2,
                      child: IconButton(
                        tooltip: watched ? (s.ar ? 'مش متشافة' : 'Unwatched') : (s.ar ? 'متشافة' : 'Watched'),
                        onPressed: widget.onToggleWatched,
                        icon: Icon(watched ? Icons.check_circle_rounded : Icons.check_circle_outline_rounded,
                            color: watched ? kAccent : Colors.white70, size: 22),
                      ),
                    ),
                    if (mins != null && mins > 0)
                      PositionedDirectional(
                        bottom: 8,
                        end: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(color: const Color(0xB3000000), borderRadius: BorderRadius.circular(6)),
                          child: Text(s.minutes(mins), style: TextStyle(color: kOnMedia, fontSize: 11.5)),
                        ),
                      ),
                    if (frac > 0) Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(frac)),
                  ]),
                ),
              ),
            ),
            const SizedBox(height: 10),
            BidiText(widget.still == null ? title : '${e.number}. $title',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontWeight: FontWeight.w700, fontSize: 14.5, color: widget.isNext ? kAccent : kText)),
            if (plot != null) ...[
              const SizedBox(height: 3),
              BidiText(plot,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: kMuted, fontSize: 12.5, height: 1.45)),
            ],
          ]),
        ),
      ),
    );
  }
}

class _EpisodeGridDelegate extends SliverGridDelegate {
  const _EpisodeGridDelegate();

  static const _maxExtent = 330.0;
  static const _mainSpacing = 22.0;
  static const _crossSpacing = 18.0;
  static const _textBlock = 86.0;

  @override
  SliverGridLayout getLayout(SliverConstraints constraints) {
    final width = constraints.crossAxisExtent;
    final columns = ((width + _crossSpacing) / (_maxExtent + _crossSpacing)).ceil().clamp(1, 12);
    final tileWidth = (width - _crossSpacing * (columns - 1)) / columns;
    final tileHeight = tileWidth * 9 / 16 + _textBlock;
    return SliverGridRegularTileLayout(
      crossAxisCount: columns,
      mainAxisStride: tileHeight + _mainSpacing,
      crossAxisStride: tileWidth + _crossSpacing,
      childMainAxisExtent: tileHeight,
      childCrossAxisExtent: tileWidth,
      reverseCrossAxis: axisDirectionIsReversed(constraints.crossAxisDirection),
    );
  }

  @override
  bool shouldRelayout(_EpisodeGridDelegate oldDelegate) => false;
}

/// The first other copy in [versions] (best quality first) whose episodes
/// [loads], trying at most [max] copies. Errors count as not loading.
Future<MediaItem?> firstLoadableCopy(
    List<MediaItem> versions, int currentId, Future<bool> Function(MediaItem) loads,
    {int max = 3}) async {
  var tried = 0;
  for (final v in versions) {
    if (v.id == currentId) continue;
    if (tried++ >= max) break;
    try {
      if (await loads(v)) return v;
    } catch (_) {}
  }
  return null;
}

/// Quality label for a copy of a show; copies sharing a label get a number
/// ("HD", "HD 2") so the chips stay tellable apart.
String versionChipLabel(List<MediaItem> versions, MediaItem v) {
  final base = qualityLabel(v.quality);
  final same = versions.where((x) => qualityLabel(x.quality) == base).toList();
  final i = same.indexWhere((x) => x.id == v.id);
  return i <= 0 ? base : '$base ${i + 1}';
}
