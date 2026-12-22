import 'dart:convert';

import '../core/normalize.dart';
import '../core/smart_names.dart';

// ---------- defensive parsing (Xtream panels mix strings / numbers) ----------

int? toInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is double) return v.toInt();
  final s = '$v'.trim();
  return int.tryParse(s) ?? double.tryParse(s)?.toInt();
}

double toDouble(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse('$v'.trim()) ?? 0;
}

String? toStr(dynamic v) {
  if (v == null) return null;
  final s = '$v'.trim();
  return (s.isEmpty || s == 'null') ? null : s;
}

/// First non-empty string from a value that may be a string or a list.
String? firstStr(dynamic v) {
  if (v is List) {
    for (final e in v) {
      final s = toStr(e);
      if (s != null) return s;
    }
    return null;
  }
  return toStr(v);
}

// ---------- account ----------

class Account {
  final String server;
  final String username;
  final String password;

  const Account({
    required this.server,
    required this.username,
    required this.password,
  });

  /// Normalised base URL: scheme + host[:port], no trailing slash.
  String get base {
    var s = server.trim();
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'http://$s';
    }
    final cut = s.indexOf('/player_api.php');
    if (cut > 0) s = s.substring(0, cut);
    final cut2 = s.indexOf('/get.php');
    if (cut2 > 0) s = s.substring(0, cut2);
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  Map<String, String> toJson() =>
      {'server': server, 'username': username, 'password': password};

  factory Account.fromJson(Map<String, dynamic> j) => Account(
        server: j['server'] as String,
        username: j['username'] as String,
        password: j['password'] as String,
      );

  String encode() => jsonEncode(toJson());
}

// ---------- catalog ----------

enum MediaKind { live, movie, series }

extension MediaKindX on MediaKind {
  String get key => switch (this) {
        MediaKind.live => 'live',
        MediaKind.movie => 'movie',
        MediaKind.series => 'series',
      };

  static MediaKind parse(String s) => switch (s) {
        'live' => MediaKind.live,
        'movie' => MediaKind.movie,
        _ => MediaKind.series,
      };
}

class Category {
  final String id;
  final String name;

  /// Name the user gave this category in "Manage content" (shown as is).
  final String? customName;
  Category(this.id, this.name, {this.customName});

  late final String _clean = cleanCategoryName(name);

  /// User-facing name: the user's rename, else the smart (cleaned) name, or
  /// the provider's raw name when Smart names is off.
  String get title => customName ?? (SmartNames.enabled ? _clean : name.trim());
}

/// A live channel offered in several qualities, best first.
class ChannelGroup {
  final List<MediaItem> variants;
  ChannelGroup(this.variants);
  MediaItem get primary => variants.first;
  bool get hasVariants => variants.length > 1;
}

/// Channel id → its quality variants (best first). Filled by
/// [groupChannels]; the player uses it for the quality picker and to fall
/// back to another quality when a stream keeps failing.
final Map<int, List<MediaItem>> liveVariants = {};

/// Groups live channels whose names only differ by quality tags
/// ("beIN SPORTS 1 4K" / "beIN SPORTS 1 HD"), keeping first-seen order.
/// With Smart names off every channel stays on its own.
List<ChannelGroup> groupChannels(Iterable<MediaItem> items) {
  final groups = <String, List<(int, MediaItem)>>{};
  var i = 0;
  for (final m in items) {
    var key = SmartNames.enabled ? channelGroupKey(m.name) : '';
    if (key.isEmpty) key = 'id:${m.id}';
    (groups[key] ??= []).add((i++, m));
  }
  final out = <ChannelGroup>[];
  for (final list in groups.values) {
    // Best quality first; ties keep their original order (stable).
    list.sort((a, b) {
      final q = b.$2.quality.compareTo(a.$2.quality);
      return q != 0 ? q : a.$1.compareTo(b.$1);
    });
    final variants = [for (final e in list) e.$2];
    if (variants.length > 1) {
      for (final v in variants) {
        liveVariants[v.id] = variants;
      }
    } else {
      // A channel that used to group (another playlist, Smart names on,
      // a wider page) must not keep stale variants once it stands alone.
      liveVariants.remove(variants.single.id);
    }
    out.add(ChannelGroup(variants));
  }
  return out;
}

/// How many rows of [lookahead] (the rows right after a loaded page) to
/// pull into the page so quality variants of already-loaded channels
/// don't split across the page boundary: everything up to and including
/// the furthest lookahead row whose smart-name group is already loaded.
/// Rows in between come along (the keyset cursor can't skip them), so
/// the result is a prefix length. 0 when Smart names is off or nothing
/// in the lookahead belongs to a loaded group. Variants further away
/// than the lookahead window still merge when their page loads, because
/// grouping runs over all loaded rows — they just appear as a variant
/// upgrade on the existing card rather than a second card.
int groupCarryCount(Iterable<MediaItem> loaded, List<MediaItem> lookahead) {
  if (!SmartNames.enabled || lookahead.isEmpty) return 0;
  final keys = <String>{
    for (final m in loaded)
      if (channelGroupKey(m.name) case final k when k.isNotEmpty) k,
  };
  if (keys.isEmpty) return 0;
  var carry = 0;
  for (var i = 0; i < lookahead.length; i++) {
    if (keys.contains(channelGroupKey(lookahead[i].name))) carry = i + 1;
  }
  return carry;
}

/// Collapses FHD/4K/SD copies of the same title, keeping the best quality
/// copy at the position of the first one seen.
List<MediaItem> dedupeItems(Iterable<MediaItem> items, {int? limit}) {
  final index = <String, int>{};
  final out = <MediaItem>[];
  for (final m in items) {
    final k = m.dedupeKey;
    final at = index[k];
    if (at != null) {
      if (m.quality > out[at].quality) out[at] = m;
      continue;
    }
    if (limit != null && out.length >= limit) continue;
    index[k] = out.length;
    out.add(m);
  }
  return out;
}

final _q4k = RegExp(r'\b(4K|UHD|2160P?)\b', caseSensitive: false);
final _qFhd = RegExp(r'\b(FHD|1080P?)\b', caseSensitive: false);
final _qHd = RegExp(r'\b(HD|720P?)\b', caseSensitive: false);
final _qLow = RegExp(r'\b(SD|LOW|480P?|360P?)\b', caseSensitive: false);

/// 4 = 4K, 3 = FHD, 2 = HD / unknown, 1 = SD / low.
int qualityOf(String name) {
  if (_q4k.hasMatch(name)) return 4;
  if (_qFhd.hasMatch(name)) return 3;
  if (_qLow.hasMatch(name)) return 1;
  if (_qHd.hasMatch(name)) return 2;
  return 2;
}

/// Whether [name] names its quality itself (4K, FHD, HD, SD...).
bool hasQualityTag(String name) =>
    _q4k.hasMatch(name) || _qFhd.hasMatch(name) || _qLow.hasMatch(name) || _qHd.hasMatch(name);

String qualityLabel(int q) => switch (q) { 4 => '4K', 3 => 'FHD', 1 => 'SD', _ => 'HD' };

class MediaItem {
  final MediaKind kind;
  final int id;
  final String name;
  final String? image;
  final String? categoryId;
  final double rating;
  final int added;
  final String? ext;
  final String? year;
  final String? backdrop;
  final String? tmdb;
  final String? plot;
  final String? genre;

  /// Provider channel number (live only); used as the live paging cursor.
  final int? channelNum;

  MediaItem({
    required this.kind,
    required this.id,
    required this.name,
    this.image,
    this.categoryId,
    this.rating = 0,
    this.added = 0,
    this.ext,
    this.year,
    this.backdrop,
    this.tmdb,
    this.plot,
    this.genre,
    this.channelNum,
    String? pTitle,
    String? pKey,
    int? pQuality,
    String? pNorm,
  })  : _pTitle = pTitle,
        _pKey = pKey,
        _pQuality = pQuality,
        _pNorm = pNorm;

  // Precomputed at sync time (see CatalogSync); computed lazily as a fallback.
  final String? _pTitle;
  final String? _pKey;
  final int? _pQuality;
  final String? _pNorm;

  /// Clean, user-facing title (computed once).
  late final String _vodTitle = _pTitle ?? displayTitle(name);
  late final String _channelTitle = cleanChannelName(name);

  /// Clean, user-facing title. Live channel names follow the Smart names
  /// setting (raw provider name when it's off); VOD titles are always clean.
  String get title => kind == MediaKind.live ? (SmartNames.enabled ? _channelTitle : name.trim()) : _vodTitle;
  late final String dedupeKey = _pKey ?? dedupeKeyOf(name, year);
  late final int quality = _pQuality ?? qualityOf(name);
  late final String norm = _pNorm ?? normalizeForSearch(name);

  /// Provider ratings are often junk (years, 10.0 defaults): keep only 0 < r < 10.
  bool get hasRating => rating > 0 && rating < 10;

  factory MediaItem.fromRow(Map<String, dynamic> r) => MediaItem(
        kind: MediaKindX.parse(r['kind'] as String),
        id: r['id'] as int,
        name: r['name'] as String,
        image: r['icon'] as String?,
        categoryId: r['category_id'] as String?,
        rating: _sane((r['rating'] as num?)?.toDouble() ?? 0),
        added: (r['added'] as int?) ?? 0,
        ext: r['ext'] as String?,
        year: r['year'] as String?,
        backdrop: r['backdrop'] as String?,
        tmdb: r['tmdb'] as String?,
        plot: r['plot'] as String?,
        genre: r['genre'] as String?,
        channelNum: r['num'] as int?,
        pTitle: r['title'] as String?,
        pKey: r['dkey'] as String?,
        pQuality: r['q'] as int?,
        pNorm: r['norm'] as String?,
      );
}

double _sane(double r) => (r > 0 && r < 10) ? r : 0;

// ---------- series episodes ----------

class EpisodeInfo {
  final int id;
  final int season;
  final int number;
  final String title;
  final String? image;
  final String? plot;
  final String ext;
  final int? durationSecs;

  const EpisodeInfo({
    required this.id,
    required this.season,
    required this.number,
    required this.title,
    required this.ext,
    this.image,
    this.plot,
    this.durationSecs,
  });
}

/// Parses `get_series_info` episodes, which panels return either as
/// a map keyed by season or as a (nested) list.
List<EpisodeInfo> parseEpisodes(Map<String, dynamic> info) {
  final out = <EpisodeInfo>[];
  final seen = <int>{};

  void visit(dynamic value, {int? seasonHint, int? episodeHint}) {
    if (value is List) {
      for (var i = 0; i < value.length; i++) {
        visit(value[i], seasonHint: seasonHint, episodeHint: i + 1);
      }
      return;
    }
    if (value is! Map) return;

    if (value['episodes'] is Map || value['episodes'] is List) {
      visit(value['episodes'], seasonHint: toInt(value['season']) ?? seasonHint);
      return;
    }

    final id = toInt(value['id']) ?? toInt(value['stream_id']);
    if (id != null && id > 0) {
      if (!seen.add(id)) return;
      final meta = value['info'] is Map ? value['info'] as Map : const {};
      final season = toInt(value['season']) ?? seasonHint ?? 1;
      final number = toInt(value['episode_num']) ?? toInt(value['episode_number']) ??
          episodeHint ?? (out.where((e) => e.season == season).length + 1);
      out.add(EpisodeInfo(
        id: id, season: season, number: number,
        title: toStr(value['title']) ?? 'Episode $number',
        ext: toStr(value['container_extension']) ?? 'mp4',
        image: toStr(meta['movie_image']) ?? toStr(meta['cover_big']),
        plot: toStr(meta['plot']), durationSecs: toInt(meta['duration_secs']),
      ));
      return;
    }

    for (final entry in value.entries) {
      final number = toInt(entry.key);
      if (seasonHint == null) {
        visit(entry.value, seasonHint: number);
      } else {
        visit(entry.value, seasonHint: seasonHint, episodeHint: number);
      }
    }
  }

  visit(info['episodes']);
  out.sort((a, b) =>
      a.season != b.season ? a.season.compareTo(b.season) : a.number.compareTo(b.number));
  return out;
}

// ---------- watch progress ----------

class ProgressEntry {
  final String key; // m:<vodId> | e:<episodeId>
  final String kind; // movie | episode
  final int itemId;
  final int? seriesId;
  final int? season;
  final int? episode;
  final String title;
  final String? subtitle;
  final String? image;
  final String? ext;
  final int positionMs;
  final int durationMs;
  final bool watched;
  final bool queued;
  final int updatedAt;

  const ProgressEntry({
    required this.key,
    required this.kind,
    required this.itemId,
    required this.title,
    this.seriesId,
    this.season,
    this.episode,
    this.subtitle,
    this.image,
    this.ext,
    this.positionMs = 0,
    this.durationMs = 0,
    this.watched = false,
    this.queued = false,
    required this.updatedAt,
  });

  double get fraction =>
      durationMs <= 0 ? 0 : (positionMs / durationMs).clamp(0.0, 1.0);

  int get minutesLeft => ((durationMs - positionMs) / 60000).ceil().clamp(0, 9999);

  factory ProgressEntry.fromRow(Map<String, dynamic> r) => ProgressEntry(
        key: r['key'] as String,
        kind: r['kind'] as String,
        itemId: r['item_id'] as int,
        seriesId: r['series_id'] as int?,
        season: r['season'] as int?,
        episode: r['episode'] as int?,
        title: r['title'] as String,
        subtitle: r['subtitle'] as String?,
        image: r['image'] as String?,
        ext: r['ext'] as String?,
        positionMs: r['position_ms'] as int,
        durationMs: r['duration_ms'] as int,
        watched: (r['watched'] as int) == 1,
        queued: (r['queued'] as int) == 1,
        updatedAt: r['updated_at'] as int,
      );
}

String movieKey(int id) => 'm:$id';
String episodeKey(int id) => 'e:$id';
