import 'package:flutter/material.dart';

import '../core/normalize.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/progress_repo.dart';
import '../state/app_state.dart';
import 'play_request.dart';
import 'screens/details_movie.dart';
import 'screens/details_series.dart';
import 'screens/player.dart';
import 'widgets/poster_flight.dart';

AppState get _app => AppState.instance;

Route<T> _fade<T>(Widget page) => PageRouteBuilder<T>(
      pageBuilder: (_, __, ___) => page,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      // Reduce Motion (Mac, iPhone, Windows) swaps the fade for a cut.
      transitionsBuilder: (context, a, __, child) =>
          MediaQuery.disableAnimationsOf(context) ? child : FadeTransition(opacity: a, child: child),
    );

void openItem(BuildContext context, MediaItem item) {
  final origin = PosterFlight.take(item);
  switch (item.kind) {
    case MediaKind.live:
      playLive(context, item);
    case MediaKind.movie:
      _openDetails(context, MovieDetailsScreen(item: item), origin);
    case MediaKind.series:
      _openDetails(context, SeriesDetailsScreen(item: item), origin);
  }
}

/// Details page; grows out of the tapped poster when the card recorded one.
void _openDetails(BuildContext context, Widget page, PosterOrigin? origin) {
  final nav = Navigator.of(context);
  final box = nav.context.findRenderObject();
  final offset = box is RenderBox && box.attached ? box.localToGlobal(Offset.zero) : Offset.zero;
  nav.push(PosterFlight.route(page, origin: origin, navOffset: offset));
}

/// True while a player is open (or opening): a second click or Enter on a
/// poster must not stack a second player on the first.
bool _playerOpen = false;

Future<void> _play(BuildContext context, PlayRequest r) async {
  if (_playerOpen) return;
  _playerOpen = true;
  try {
    await Navigator.of(context, rootNavigator: true).push(_fade(PlayerScreen(request: r)));
  } finally {
    _playerOpen = false;
  }
}

/// Opens the live player; completes when it closes, so callers underneath
/// (multiview) can pause while it is on top and resume after.
Future<void> playLive(BuildContext context, MediaItem item, {List<MediaItem>? list}) =>
    _play(context, liveRequest(item, list: list));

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

String fmtClock(int ms) {
  final t = Duration(milliseconds: ms);
  final h = t.inHours;
  final m = t.inMinutes.remainder(60).toString().padLeft(h > 0 ? 2 : 1, '0');
  final sec = t.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$sec' : '$m:$sec';
}

/// Chillio-style prompt: resume where you stopped, or start over.
/// Returns the start position in ms, or null if the user cancelled.
Future<int?> askResume(BuildContext context, ProgressEntry? saved, String title) async {
  if (saved == null || saved.watched || saved.queued || saved.positionMs < ProgressRepo.minResumeMs) {
    return 0;
  }
  final ar = _app.locale.languageCode == 'ar';
  final r = await showDialog<int>(
    context: context,
    builder: (c) => Dialog(
      backgroundColor: kSurface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(value: saved.fraction, minHeight: 5, color: kAccent,
                  backgroundColor: kFg.withValues(alpha: 0.15)),
            ),
            const SizedBox(height: 6),
            Text(ar ? 'وقفت عند ${fmtClock(saved.positionMs)} · فاضل ${saved.minutesLeft} د'
                    : 'Stopped at ${fmtClock(saved.positionMs)} · ${saved.minutesLeft} min left',
                style: TextStyle(color: kMuted, fontSize: 13)),
            const SizedBox(height: 20),
            FilledButton.icon(
              autofocus: true,
              onPressed: () => Navigator.of(c).pop(saved.positionMs),
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(ar ? 'كمّل من ${fmtClock(saved.positionMs)}' : 'Resume from ${fmtClock(saved.positionMs)}'),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(c).pop(0),
              icon: const Icon(Icons.replay_rounded),
              label: Text(ar ? 'ابدأ من الأول' : 'Start over'),
            ),
          ]),
        ),
      ),
    ),
  );
  return r;
}

Future<void> playMovie(BuildContext context, MediaItem item, Map<String, dynamic>? details,
    {bool fromStart = false, bool ask = true}) async {
  final info = details?['info'] is Map ? Map<String, dynamic>.from(details!['info'] as Map) : null;
  final data =
      details?['movie_data'] is Map ? Map<String, dynamic>.from(details!['movie_data'] as Map) : null;
  final ext = toStr(data?['container_extension']) ?? item.ext ?? 'mp4';
  final saved = _app.progress.get(movieKey(item.id));
  var start = (!fromStart && saved != null && !saved.watched) ? saved.positionMs : 0;
  if (!fromStart && ask && start > 0) {
    final r = await askResume(context, saved, item.title);
    if (r == null || !context.mounted) return;
    start = r;
  }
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

/// Builds a ready-to-play episode request (with the following episodes queued).
PlayRequest episodeRequestAt(MediaItem show, Map<String, dynamic>? details, List<EpisodeInfo> episodes, int index,
    {int startMs = 0}) {
  final tmdb = showTmdbFrom(details, show);
  final queue = [for (final e in episodes.skip(index + 1)) _episodeRequest(show, tmdb, e)];
  return _episodeRequest(show, tmdb, episodes[index], startMs: startMs).copyWith(queue: queue);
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
    bool fromStart = false,
    bool ask = true}) async {
  final ep = episodes[index];
  final saved = _app.progress.get(episodeKey(ep.id));
  var start = (!fromStart && saved != null && !saved.watched && !saved.queued) ? saved.positionMs : 0;
  if (!fromStart && ask && start > 0) {
    final r = await askResume(context, saved,
        '${show.title} · S${ep.season}:E${ep.number}');
    if (r == null || !context.mounted) return;
    start = r;
  }
  return _play(context, episodeRequestAt(show, details, episodes, index, startMs: start));
}

/// Picks the episode to continue: unfinished one, else the one after
/// the last watched, else the first.
int nextEpisodeIndex(int seriesId, List<EpisodeInfo> episodes) {
  if (episodes.isEmpty) return 0;
  final last = _app.progress.latestForSeries(seriesId);
  if (last == null) return 0;
  final i = episodes.indexWhere((e) => e.id == last.itemId);
  if (i < 0) return 0;
  if (last.watched || ProgressRepo.isFinished(last.positionMs, last.durationMs)) {
    return (i + 1 < episodes.length) ? i + 1 : i;
  }
  return i;
}

/// Resumes straight from a "Continue watching" card ([fromStart]: Start over).
Future<void> resumeEntry(BuildContext context, ProgressEntry e, {bool fromStart = false}) async {
  if (e.kind == 'movie') {
    final item = _app.catalog.item(MediaKind.movie, e.itemId) ??
        MediaItem(kind: MediaKind.movie, id: e.itemId, name: e.title, image: e.image, ext: e.ext);
    final details = _app.catalog.cachedDetails('vod:${e.itemId}');
    await playMovie(context, item, details, ask: false, fromStart: fromStart);
    return;
  }
  final sid = e.seriesId;
  if (sid == null) return;
  final show = _app.catalog.item(MediaKind.series, sid) ??
      MediaItem(kind: MediaKind.series, id: sid, name: e.title, image: e.image);
  try {
    final details = await _app.catalog.details(
      'series:$sid',
      () => _app.api.seriesInfo(sid),
      cacheUsable: (data) => parseEpisodes(data).any((episode) => episode.id == e.itemId),
    );
    final eps = parseEpisodes(details);
    _app.progress.setSeriesTotal(sid, eps.length);
    var idx = eps.indexWhere((x) => x.id == e.itemId);
    if (idx < 0) idx = nextEpisodeIndex(sid, eps);
    if (eps.isEmpty || !context.mounted) return;
    await playEpisode(context, show: show, details: details, episodes: eps, index: idx, ask: false, fromStart: fromStart);
  } catch (_) {
    if (context.mounted) {
      Navigator.of(context).push(_fade(SeriesDetailsScreen(item: show)));
    }
  }
}
