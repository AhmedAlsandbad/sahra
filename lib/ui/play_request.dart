import '../data/models.dart';

/// Everything the player needs to play, persist progress, and scrobble.
class PlayRequest {
  final String kind; // live | movie | episode
  final int id;
  final String url;
  final String title; // movie / show / channel name
  final String? subtitle; // e.g. "S1:E3 · Episode title"
  final String? image;
  final String? ext;
  final int? seriesId;
  final int? season;
  final int? episode;
  final String? tmdb; // movie tmdb or show tmdb
  final String? year;
  final int startMs;
  final List<PlayRequest> queue; // following episodes
  final List<MediaItem> channels; // live: the list being zapped through
  final int channelIndex;

  const PlayRequest({
    required this.kind,
    required this.id,
    required this.url,
    required this.title,
    this.subtitle,
    this.image,
    this.ext,
    this.seriesId,
    this.season,
    this.episode,
    this.tmdb,
    this.year,
    this.startMs = 0,
    this.queue = const [],
    this.channels = const [],
    this.channelIndex = 0,
  });

  bool get isLive => kind == 'live';
  bool get isEpisode => kind == 'episode';

  PlayRequest copyWith({int? startMs, List<PlayRequest>? queue, int? id, String? url, String? title, String? ext}) =>
      PlayRequest(
        kind: kind,
        id: id ?? this.id,
        url: url ?? this.url,
        title: title ?? this.title,
        subtitle: subtitle,
        image: image,
        ext: ext ?? this.ext,
        seriesId: seriesId,
        season: season,
        episode: episode,
        tmdb: tmdb,
        year: year,
        startMs: startMs ?? this.startMs,
        queue: queue ?? this.queue,
        channels: channels,
        channelIndex: channelIndex,
      );
}
