import 'package:flutter/material.dart';

import '../core/normalize.dart';
import '../data/models.dart';
import '../data/progress_repo.dart';
import '../state/app_state.dart';
import 'play_request.dart';
import 'screens/details_movie.dart';
import 'screens/details_series.dart';
import 'screens/player.dart';

AppState get _app => AppState.instance;

Route<T> _fade<T>(Widget page) => PageRouteBuilder<T>(
      pageBuilder: (_, __, ___) => page,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      transitionsBuilder: (_, a, __, child) => FadeTransition(opacity: a, child: child),
    );

void openItem(BuildContext context, MediaItem item) {
  switch (item.kind) {
    case MediaKind.live:
      playLive(context, item);
    case MediaKind.movie:
      Navigator.of(context).push(_fade(MovieDetailsScreen(item: item)));
    case MediaKind.series:
      Navigator.of(context).push(_fade(SeriesDetailsScreen(item: item)));
  }
}

Future<void> _play(BuildContext context, PlayRequest r) =>
    Navigator.of(context, rootNavigator: true).push(_fade(PlayerScreen(request: r)));

void playLive(BuildContext context, MediaItem item, {List<MediaItem>? list}) {
  _play(context, liveRequest(item, list: list));
}

PlayRequest liveRequest(MediaItem item, {List<MediaItem>? list}) {
  _app.prefs.addRecentLive(item.id);
  final channels = list ?? const <MediaItem>[];
  final idx = channels.indexWhere((c) => c.id == item.id);
  return PlayRequest(
    kind: 'live',
    id: item.id,
    url: _app.api.liveUrl(item.id),
    title: item.title,
    image: item.image,
    channels: idx < 0 ? const [] : channels,
    channelIndex: idx < 0 ? 0 : idx,
  );
}

Future<void> playMovie(BuildContext context, MediaItem item, Map<String, dynamic>? details,
    {bool fromStart = false}) {
  final info = details?['info'] is Map ? Map<String, dynamic>.from(details!['info'] as Map) : null;
  final data =
      details?['movie_data'] is Map ? Map<String, dynamic>.from(details!['movie_data'] as Map) : null;
  final ext = toStr(data?['container_extension']) ?? item.ext ?? 'mp4';
  final saved = _app.progress.get(movieKey(item.id));
  final start = (!fromStart && saved != null && !saved.watched) ? saved.positionMs : 0;
  return _play(
    context,
    PlayRequest(
      kind: 'movie',
      id: item.id,
      url: _app.api.movieUrl(item.id, ext),
      title: item.title,
      image: item.image,
      ext: ext,
      tmdb: toStr(info?['tmdb_id']) ?? item.tmdb,
      year: item.year,
      startMs: start,
    ),
  );
}

PlayRequest _episodeRequest(MediaItem show, String? showTmdb, EpisodeInfo ep, {int startMs = 0}) =>
    PlayRequest(
      kind: 'episode',
      id: ep.id,
      url: _app.api.episodeUrl(ep.id, ep.ext),
      title: show.title,
      subtitle:
          'S${ep.season}:E${ep.number} · ${episodeTitle(ep.title, ep.number, _app.locale.languageCode == 'ar')}',
      image: ep.image ?? show.backdrop ?? show.image,
      ext: ep.ext,
      seriesId: show.id,
      season: ep.season,
      episode: ep.number,
      tmdb: showTmdb,
      year: show.year,
      startMs: startMs,
    );

String? showTmdbFrom(Map<String, dynamic>? details, MediaItem show) {
  final info = details?['info'] is Map ? details!['info'] as Map : const {};
  return toStr(info['tmdb']) ?? toStr(info['tmdb_id']) ?? show.tmdb;
}

Future<void> playEpisode(BuildContext context,
    {required MediaItem show,
    required Map<String, dynamic>? details,
    required List<EpisodeInfo> episodes,
    required int index,
    bool fromStart = false}) {
  final tmdb = showTmdbFrom(details, show);
  final ep = episodes[index];
  final saved = _app.progress.get(episodeKey(ep.id));
  final start = (!fromStart && saved != null && !saved.watched) ? saved.positionMs : 0;
  final queue = [
    for (final e in episodes.skip(index + 1).take(40)) _episodeRequest(show, tmdb, e),
  ];
  return _play(context, _episodeRequest(show, tmdb, ep, startMs: start).copyWith(queue: queue));
}

/// Picks the episode to continue: unfinished one, else the one after
/// the last watched, else the first.
int nextEpisodeIndex(int seriesId, List<EpisodeInfo> episodes) {
  if (episodes.isEmpty) return 0;
  final last = _app.progress.latestForSeries(seriesId);
  if (last == null) return 0;
  final i = episodes.indexWhere((e) => e.id == last.itemId);
  if (i < 0) return 0;
  if (last.watched || last.fraction >= ProgressRepo.watchedThreshold) {
    return (i + 1 < episodes.length) ? i + 1 : i;
  }
  return i;
}

/// Resumes straight from a "Continue watching" card.
Future<void> resumeEntry(BuildContext context, ProgressEntry e) async {
  if (e.kind == 'movie') {
    final item = _app.catalog.item(MediaKind.movie, e.itemId) ??
        MediaItem(kind: MediaKind.movie, id: e.itemId, name: e.title, image: e.image, ext: e.ext);
    final details = _app.catalog.cachedDetails('vod:${e.itemId}');
    await playMovie(context, item, details);
    return;
  }
  final sid = e.seriesId;
  if (sid == null) return;
  final show = _app.catalog.item(MediaKind.series, sid) ??
      MediaItem(kind: MediaKind.series, id: sid, name: e.title, image: e.image);
  try {
    final details = await _app.catalog.details('series:$sid', () => _app.api.seriesInfo(sid));
    final eps = parseEpisodes(details);
    _app.progress.setSeriesTotal(sid, eps.length);
    var idx = eps.indexWhere((x) => x.id == e.itemId);
    if (idx < 0) idx = nextEpisodeIndex(sid, eps);
    if (eps.isEmpty || !context.mounted) return;
    await playEpisode(context, show: show, details: details, episodes: eps, index: idx);
  } catch (_) {
    if (context.mounted) {
      Navigator.of(context).push(_fade(SeriesDetailsScreen(item: show)));
    }
  }
}
