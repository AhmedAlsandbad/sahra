import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;

import '../core/db.dart';
import '../core/json_isolate.dart';
import '../core/normalize.dart';
import 'catalog_repo.dart';
import 'models.dart';

class CastMember {
  final String name;
  final String? character;
  final String? photo;
  final int? id;
  const CastMember(this.name, this.character, this.photo, [this.id]);
}

class PersonInfo {
  final int id;
  final String name;
  final String? photo;
  final String? bio;
  final String? birthday;
  final String? place;
  final String? department;
  final List<TmdbRef> movies;
  final List<TmdbRef> shows;
  const PersonInfo({
    required this.id,
    required this.name,
    this.photo,
    this.bio,
    this.birthday,
    this.place,
    this.department,
    this.movies = const [],
    this.shows = const [],
  });
}

class TmdbRef {
  final int id;
  final String title;
  final String? originalTitle;
  final String? year;
  final String? poster;
  final double popularity;
  const TmdbRef(this.id, this.title, this.originalTitle, this.year, [this.poster, this.popularity = 0]);
}

class TmdbInfo {
  final int id;
  final String? backdrop;
  final String? logo;
  final String? poster;
  final String? overview;
  final List<String> genres;
  final int? runtime;
  final double? vote;
  final int? voteCount;
  final String? tagline;
  final String? status;
  final String? certification;
  final String? originalLanguage;
  final String? originalTitle;
  final String? director;
  final List<String> creators;
  final List<String> networks;
  final String? releaseDate;
  final String? firstAirDate;
  final String? lastAirDate;
  final int? episodeRuntime;
  final List<CastMember> cast;
  final List<TmdbRef> related;

  const TmdbInfo({
    required this.id,
    this.backdrop,
    this.logo,
    this.poster,
    this.overview,
    this.genres = const [],
    this.runtime,
    this.vote,
    this.voteCount,
    this.tagline,
    this.status,
    this.certification,
    this.originalLanguage,
    this.originalTitle,
    this.director,
    this.creators = const [],
    this.networks = const [],
    this.releaseDate,
    this.firstAirDate,
    this.lastAirDate,
    this.episodeRuntime,
    this.cast = const [],
    this.related = const [],
  });
}

/// Copies only [keys] that are present (and non-null) from [m].
Map<String, dynamic> _pick(Map m, List<String> keys) => {
      for (final k in keys)
        if (m[k] != null) k: m[k],
    };

List<Map<String, dynamic>> _pickList(dynamic v, List<String> keys, {int? take}) {
  if (v is! List) return const [];
  final maps = v.whereType<Map>();
  return (take == null ? maps : maps.take(take)).map((m) => _pick(m, keys)).toList();
}

/// Strips a raw TMDB movie/tv payload (with appended credits,
/// recommendations, similar, images, release_dates, content_ratings) down to
/// exactly the fields [TmdbService.parseTitlePayload] reads, so the details
/// cache stores a fraction of the original bytes. Parse output is unchanged:
/// the one logo the parser would pick for [language] is kept, cast is capped
/// at the parser's 20, crew keeps only directors, and certification blocks
/// keep only the winning region/entry the parser would select.
Map<String, dynamic> stripTmdbTitlePayload(Map<String, dynamic> j, String language) {
  final out = _pick(j, const [
    'id',
    'backdrop_path',
    'poster_path',
    'overview',
    'runtime',
    'vote_average',
    'vote_count',
    'tagline',
    'status',
    'original_language',
    'original_title',
    'original_name',
    'release_date',
    'first_air_date',
    'last_air_date',
  ]);
  // Genres: parser stringifies name even when missing, so keep the key.
  if (j['genres'] is List) {
    out['genres'] = (j['genres'] as List)
        .whereType<Map>()
        .map((g) => <String, dynamic>{'name': g['name']})
        .toList();
  }
  if (j['episode_run_time'] is List && (j['episode_run_time'] as List).isNotEmpty) {
    out['episode_run_time'] = [(j['episode_run_time'] as List).first];
  }
  out['created_by'] = _pickList(j['created_by'], const ['name']);
  out['networks'] = _pickList(j['networks'], const ['name']);

  final images = j['images'];
  if (images is Map && images['logos'] is List) {
    final logos = (images['logos'] as List).whereType<Map>().toList();
    Map? pick = logos.cast<Map?>().firstWhere((l) => l?['iso_639_1'] == language, orElse: () => null);
    pick ??= logos.cast<Map?>().firstWhere((l) => l?['iso_639_1'] == 'en', orElse: () => null);
    pick ??= logos.isNotEmpty ? logos.first : null;
    if (pick != null) {
      out['images'] = {
        'logos': [_pick(pick, const ['iso_639_1', 'file_path'])],
      };
    }
  }

  final credits = j['credits'];
  if (credits is Map) {
    out['credits'] = {
      'cast': _pickList(credits['cast'], const ['name', 'character', 'profile_path', 'id'], take: 20),
      if (credits['crew'] is List)
        'crew': (credits['crew'] as List)
            .whereType<Map>()
            .where((c) => c['job'] == 'Director')
            .map((c) => _pick(c, const ['name', 'job']))
            .toList(),
    };
  }

  for (final key in ['recommendations', 'similar']) {
    final block = j[key];
    if (block is Map && block['results'] is List) {
      out[key] = {
        'results': _pickList(block['results'], const [
          'id',
          'title',
          'name',
          'original_title',
          'original_name',
          'release_date',
          'first_air_date',
          'vote_average',
        ]),
      };
    }
  }

  // Certification: keep only the region/entry the parser's US-first scan
  // would land on, in each block, so its selection logic is untouched.
  final releaseDates = j['release_dates'];
  if (releaseDates is Map && releaseDates['results'] is List) {
    final regions = (releaseDates['results'] as List).whereType<Map>().toList()
      ..sort((a, b) => (a['iso_3166_1'] == 'US' ? 0 : 1).compareTo(b['iso_3166_1'] == 'US' ? 0 : 1));
    for (final region in regions) {
      final dates = region['release_dates'];
      if (dates is! List) continue;
      final winner =
          dates.whereType<Map>().cast<Map?>().firstWhere((d) => toStr(d?['certification']) != null, orElse: () => null);
      if (winner != null) {
        out['release_dates'] = {
          'results': [
            {
              'iso_3166_1': region['iso_3166_1'],
              'release_dates': [_pick(winner, const ['certification'])],
            },
          ],
        };
        break;
      }
    }
  }
  final contentRatings = j['content_ratings'];
  if (contentRatings is Map && contentRatings['results'] is List) {
    final regions = (contentRatings['results'] as List).whereType<Map>().toList()
      ..sort((a, b) => (a['iso_3166_1'] == 'US' ? 0 : 1).compareTo(b['iso_3166_1'] == 'US' ? 0 : 1));
    final winner =
        regions.cast<Map?>().firstWhere((r) => toStr(r?['rating']) != null, orElse: () => null);
    if (winner != null) {
      out['content_ratings'] = {
        'results': [_pick(winner, const ['iso_3166_1', 'rating'])],
      };
    }
  }
  return out;
}

/// Strips a raw TMDB season payload to the episode fields the app reads
/// (number, still, name, overview). Runtime/air_date are not read anywhere,
/// so they are dropped too.
Map<String, dynamic> stripTmdbSeasonPayload(Map<String, dynamic> j) => {
      if (j['episodes'] is List)
        'episodes': _pickList(j['episodes'], const ['episode_number', 'still_path', 'name', 'overview']),
    };

/// Strips a raw TMDB person payload (with combined_credits) to the fields
/// the person page reads. Crew credits are dropped entirely (never shown);
/// cast keeps popularity because filmography is sorted by it.
Map<String, dynamic> stripTmdbPersonPayload(Map<String, dynamic> j) {
  final out = _pick(j, const [
    'name',
    'profile_path',
    'biography',
    'birthday',
    'place_of_birth',
    'known_for_department',
  ]);
  final credits = j['combined_credits'];
  if (credits is Map && credits['cast'] is List) {
    out['combined_credits'] = {
      'cast': _pickList(credits['cast'], const [
        'id',
        'title',
        'name',
        'original_title',
        'original_name',
        'release_date',
        'first_air_date',
        'media_type',
        'popularity',
        'poster_path',
        'genre_ids',
      ]),
    };
  }
  return out;
}

/// TMDB enrichment: HD art, title logos, cast photos and recommendations.
/// Optional — only active once the user pastes a free API key.
class TmdbService {
  final Db db;
  final CatalogRepo catalog;
  final http.Client _client;

  TmdbService(this.db, this.catalog, {http.Client? client}) : _client = client ?? http.Client();

  static const _base = 'https://api.themoviedb.org/3';
  static String img(String path, [String size = 'w780']) => 'https://image.tmdb.org/t/p/$size$path';

  /// Key built into release builds (repo secret TMDB_KEY); empty otherwise.
  static const builtInKey = String.fromEnvironment('TMDB_KEY');

  /// The user's own key wins; otherwise the built-in one.
  String? get apiKey {
    final own = db.getKv('tmdb_key');
    if ((own ?? '').isNotEmpty) return own;
    return builtInKey.isEmpty ? null : builtInKey;
  }

  bool get usingOwnKey => (db.getKv('tmdb_key') ?? '').isNotEmpty;
  bool get enabled => (apiKey ?? '').isNotEmpty;
  void setKey(String? key) => db.setKv('tmdb_key', (key ?? '').trim().isEmpty ? null : key!.trim());

  Future<Map<String, dynamic>?> _get(String path, Map<String, String> query) async {
    final key = apiKey!;
    final bearer = key.length > 40; // v4 read token vs v3 api key
    final uri = Uri.parse('$_base$path').replace(queryParameters: {
      ...query,
      if (!bearer) 'api_key': key,
    });
    final r = await _client.get(uri, headers: {
      'Accept': 'application/json',
      if (bearer) 'Authorization': 'Bearer $key',
    }).timeout(const Duration(seconds: 20));
    // 404 is a confirmed "no such title/person/season" — callers cache
    // that briefly as `_none`. Anything else (429, 5xx, a bad key, a
    // captive portal…) is transient: throw so the details cache stores
    // nothing instead of negative-caching an outage for days.
    if (r.statusCode == 404) return null;
    if (r.statusCode != 200) {
      throw http.ClientException('TMDB HTTP ${r.statusCode}', uri);
    }
    return await decodeJsonBytesAsync(r.bodyBytes) as Map<String, dynamic>;
  }

  /// Null when the key works, otherwise a short reason.
  Future<String?> testConnection() async {
    final key = apiKey;
    if (key == null || key.isEmpty) return 'No key';
    try {
      final bearer = key.length > 40;
      final uri = Uri.parse('$_base/configuration')
          .replace(queryParameters: bearer ? null : {'api_key': key});
      final r = await _client.get(uri, headers: {
        'Accept': 'application/json',
        if (bearer) 'Authorization': 'Bearer $key',
      }).timeout(const Duration(seconds: 12));
      if (r.statusCode == 200) return null;
      if (r.statusCode == 401) return 'Invalid key (401)';
      return 'HTTP ${r.statusCode}';
    } catch (e) {
      return 'Network error';
    }
  }

  Future<int?> _findId(String type, String title, String? year) async {
    final q = cleanTitle(title);
    if (q.isEmpty) return null;
    final j = await _get('/search/$type', {
      'query': q,
      if (year != null) (type == 'movie' ? 'year' : 'first_air_date_year'): year,
    });
    final results = j?['results'];
    if (results is List && results.isNotEmpty) return toInt((results.first as Map)['id']);
    return null;
  }

  /// The next episode TMDB lists as coming for [show], or null (no key, no
  /// match, nothing announced). Cached for 12 hours.
  Future<NextAir?> nextEpisode({required int seriesId, String? tmdbId, required String title, String? year, required String language}) async {
    if (!enabled) return null;
    try {
      final raw = await catalog.details('tmdb:next:v1:$seriesId:$language', () async {
        var id = toInt(tmdbId);
        if (id == null || id <= 0) id = await _findId('tv', title, year);
        if (id == null) return <String, dynamic>{'_none': true};
        final j = await _get('/tv/$id', {'language': language == 'ar' ? 'ar' : 'en-US'});
        final n = j?['next_episode_to_air'];
        if (n is! Map) return <String, dynamic>{'_none': true};
        return <String, dynamic>{
          'air_date': n['air_date'],
          'season': n['season_number'],
          'episode': n['episode_number'],
          'name': n['name'],
        };
      }, maxAge: const Duration(hours: 12));
      if (raw['_none'] == true) return null;
      return NextAir.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  /// [type] is `movie` or `tv`.
  Future<TmdbInfo?> fetch({
    required String type,
    required String cacheKey,
    String? tmdbId,
    required String title,
    String? year,
    required String language,
  }) async {
    if (!enabled) return null;
    try {
      // v3: payloads are stripped to parsed fields before caching (see
      // stripTmdbTitlePayload); older entries simply miss and refetch.
      final raw = await catalog.details('tmdb:v3:$type:$cacheKey:$language', () async {
        var id = toInt(tmdbId);
        if (id == null || id <= 0) id = await _findId(type, title, year);
        if (id == null) return <String, dynamic>{'_none': true};
        final j = await _get('/$type/$id', {
          'language': language == 'ar' ? 'ar' : 'en-US',
          'append_to_response': 'credits,recommendations,similar,images,release_dates,content_ratings',
          'include_image_language': '$language,en,null',
        });
        return j == null ? <String, dynamic>{'_none': true} : stripTmdbTitlePayload(j, language);
      }, maxAge: const Duration(days: 7));
      if (raw['_none'] == true) return null;
      return parseTitlePayload(raw, type, language);
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static TmdbInfo parseTitlePayload(Map<String, dynamic> j, String type, String language) {
    String? path(dynamic v) => toStr(v);

    String? logo;
    final images = j['images'];
    if (images is Map && images['logos'] is List) {
      final logos = (images['logos'] as List).whereType<Map>().toList();
      Map? pick = logos.cast<Map?>().firstWhere(
            (l) => l?['iso_639_1'] == language,
            orElse: () => null,
          );
      pick ??= logos.cast<Map?>().firstWhere((l) => l?['iso_639_1'] == 'en', orElse: () => null);
      pick ??= logos.isNotEmpty ? logos.first : null;
      final p = path(pick?['file_path']);
      if (p != null) logo = img(p, 'w500');
    }

    final cast = <CastMember>[];
    final credits = j['credits'];
    if (credits is Map && credits['cast'] is List) {
      for (final c in (credits['cast'] as List).whereType<Map>().take(20)) {
        final name = toStr(c['name']);
        if (name == null) continue;
        final p = path(c['profile_path']);
        cast.add(CastMember(name, toStr(c['character']), p == null ? null : img(p, 'w185'), toInt(c['id'])));
      }
    }

    final related = <TmdbRef>[];
    final seen = <int>{};
    for (final key in ['recommendations', 'similar']) {
      final block = j[key];
      if (block is! Map || block['results'] is! List) continue;
      for (final r in (block['results'] as List).whereType<Map>()) {
        final id = toInt(r['id']);
        if (id == null || !seen.add(id)) continue;
        final t = toStr(r['title']) ?? toStr(r['name']);
        if (t == null) continue;
        related.add(TmdbRef(
          id,
          t,
          toStr(r['original_title']) ?? toStr(r['original_name']),
          extractYear(toStr(r['release_date']) ?? toStr(r['first_air_date'])),
        ));
      }
    }

    final bd = path(j['backdrop_path']);
    final ps = path(j['poster_path']);
    final episodeRuntime = (j['episode_run_time'] is List && (j['episode_run_time'] as List).isNotEmpty)
        ? toInt((j['episode_run_time'] as List).first)
        : null;
    final runtime = toInt(j['runtime']) ?? episodeRuntime;

    // All fields below are optional: cached payloads from before they were
    // appended simply parse with nulls/empties.
    String? certification;
    final releaseDates = j['release_dates'];
    if (releaseDates is Map && releaseDates['results'] is List) {
      final regions = (releaseDates['results'] as List).whereType<Map>().toList()
        ..sort((a, b) => (a['iso_3166_1'] == 'US' ? 0 : 1).compareTo(b['iso_3166_1'] == 'US' ? 0 : 1));
      for (final region in regions) {
        final dates = region['release_dates'];
        if (dates is! List) continue;
        for (final d in dates.whereType<Map>()) {
          certification = toStr(d['certification']);
          if (certification != null) break;
        }
        if (certification != null) break;
      }
    }
    final contentRatings = j['content_ratings'];
    if (certification == null && contentRatings is Map && contentRatings['results'] is List) {
      final regions = (contentRatings['results'] as List).whereType<Map>().toList()
        ..sort((a, b) => (a['iso_3166_1'] == 'US' ? 0 : 1).compareTo(b['iso_3166_1'] == 'US' ? 0 : 1));
      for (final region in regions) {
        certification = toStr(region['rating']);
        if (certification != null) break;
      }
    }

    String? director;
    if (credits is Map && credits['crew'] is List) {
      final names = (credits['crew'] as List)
          .whereType<Map>()
          .where((c) => c['job'] == 'Director')
          .map((c) => toStr(c['name']))
          .whereType<String>()
          .toList();
      if (names.isNotEmpty) director = names.join(', ');
    }
    List<String> namesOf(dynamic v) => v is List
        ? v.whereType<Map>().map((e) => toStr(e['name'])).whereType<String>().toList()
        : const [];

    return TmdbInfo(
      id: toInt(j['id']) ?? 0,
      backdrop: bd == null ? null : img(bd, 'w1280'),
      poster: ps == null ? null : img(ps, 'w500'),
      logo: logo,
      overview: toStr(j['overview']),
      genres: (j['genres'] is List)
          ? (j['genres'] as List).whereType<Map>().map((g) => '${g['name']}').toList()
          : const [],
      runtime: runtime,
      vote: (j['vote_average'] as num?)?.toDouble(),
      voteCount: toInt(j['vote_count']),
      tagline: toStr(j['tagline']),
      status: toStr(j['status']),
      certification: certification,
      originalLanguage: toStr(j['original_language']),
      originalTitle: toStr(j['original_title']) ?? toStr(j['original_name']),
      director: director,
      creators: namesOf(j['created_by']),
      networks: namesOf(j['networks']),
      releaseDate: toStr(j['release_date']),
      firstAirDate: toStr(j['first_air_date']),
      lastAirDate: toStr(j['last_air_date']),
      episodeRuntime: episodeRuntime,
      cast: cast,
      related: related,
    );
  }

  @visibleForTesting
  static Map<int, ({String? still, String? name, String? overview})> parseSeasonPayload(
      Map<String, dynamic> j) {
    if (j['episodes'] is! List) return const {};
    final out = <int, ({String? still, String? name, String? overview})>{};
    for (final e in (j['episodes'] as List).whereType<Map>()) {
      final n = toInt(e['episode_number']);
      if (n == null) continue;
      final still = toStr(e['still_path']);
      out[n] = (
        still: still == null ? null : img(still, 'w500'),
        name: toStr(e['name']),
        overview: toStr(e['overview']),
      );
    }
    return out;
  }

  @visibleForTesting
  static PersonInfo parsePersonPayload(Map<String, dynamic> j, int id) {
    final movies = <TmdbRef>[];
    final shows = <TmdbRef>[];
    final credits = j['combined_credits'];
    if (credits is Map && credits['cast'] is List) {
      final list = (credits['cast'] as List).whereType<Map>().toList()
        ..sort((a, b) => ((b['popularity'] as num?) ?? 0).compareTo((a['popularity'] as num?) ?? 0));
      for (final c in list) {
        final cid = toInt(c['id']);
        final t = toStr(c['title']) ?? toStr(c['name']);
        if (cid == null || t == null) continue;
        // Talk shows and news (guest appearances) aren't their work.
        final g = c['genre_ids'];
        if (g is List && (g.contains(10767) || g.contains(10763))) continue;
        final pp = toStr(c['poster_path']);
        final ref = TmdbRef(cid, t, toStr(c['original_title']) ?? toStr(c['original_name']),
            extractYear(toStr(c['release_date']) ?? toStr(c['first_air_date'])),
            pp == null ? null : img(pp, 'w342'), (c['popularity'] as num?)?.toDouble() ?? 0);
        (c['media_type'] == 'tv' ? shows : movies).add(ref);
      }
    }
    final p = toStr(j['profile_path']);
    return PersonInfo(
      id: id,
      name: toStr(j['name']) ?? '',
      photo: p == null ? null : img(p, 'h632'),
      bio: toStr(j['biography']),
      birthday: toStr(j['birthday']),
      place: toStr(j['place_of_birth']),
      department: toStr(j['known_for_department']),
      movies: movies,
      shows: shows,
    );
  }

  /// Episode stills, names and synopses for one season (episode number -> data).
  Future<Map<int, ({String? still, String? name, String? overview})>> season(
      int tvId, int seasonNumber, String language) async {
    if (!enabled || tvId <= 0) return const {};
    try {
      // v2: stripped payload (see stripTmdbSeasonPayload).
      final j = await catalog.details('tmdb:season:v2:$tvId:$seasonNumber:$language', () async {
        final r = await _get('/tv/$tvId/season/$seasonNumber', {'language': language == 'ar' ? 'ar' : 'en-US'});
        return r == null ? <String, dynamic>{'_none': true} : stripTmdbSeasonPayload(r);
      }, maxAge: const Duration(days: 3));
      if (j['_none'] == true) return const {};
      return parseSeasonPayload(j);
    } catch (_) {
      return const {};
    }
  }

  /// Actor / crew page data (bio + filmography), cached for 30 days.
  /// Null when TMDB is disabled or the person isn't found; network
  /// failures throw so the page can offer a retry ([force] also
  /// bypasses a cached miss).
  Future<PersonInfo?> person(int id, String language, {bool force = false}) async {
    if (!enabled) return null;
    final j = await catalog.details('tmdb:person:v3:$id:$language', () async {
      final r = await _get('/person/$id', {
        'language': language == 'ar' ? 'ar' : 'en-US',
        'append_to_response': 'combined_credits',
      });
      if (r == null) return <String, dynamic>{'_none': true};
      // Arabic bios are often empty: fall back to English.
      if (language == 'ar' && (toStr(r['biography']) == null)) {
        final en = await _get('/person/$id', {'language': 'en-US'});
        if (en != null) r['biography'] = en['biography'];
      }
      // v2: stripped payload (see stripTmdbPersonPayload), after the
      // biography fallback above has had its chance to fill the bio.
      return stripTmdbPersonPayload(r);
    }, maxAge: force ? Duration.zero : const Duration(days: 30));
    if (j['_none'] == true) return null;
    return parsePersonPayload(j, id);
  }

  /// Maps TMDB recommendations onto titles that exist in the user's library,
  /// so every suggestion is playable.
  List<MediaItem> inLibrary(List<TmdbRef> refs, MediaKind kind, {int max = 18}) {
    final out = <MediaItem>[];
    final ids = <int>{};
    for (final r in refs) {
      if (out.length >= max) break;
      MediaItem? hit;
      final byTmdb = db.raw.select(
          'SELECT * FROM items WHERE kind = ? AND tmdb = ? LIMIT 1', [kind.key, '${r.id}']);
      if (byTmdb.isNotEmpty) {
        hit = MediaItem.fromRow(byTmdb.first);
      } else {
        for (final t in [r.title, r.originalTitle]) {
          if (t == null) continue;
          final want = normalizeForSearch(cleanTitle(t));
          if (want.length < 2) continue;
          final cands = catalog.search(t, limit: 12, kind: kind);
          for (final m in cands) {
            final got = normalizeForSearch(cleanTitle(m.name));
            final yearOk = r.year == null || m.year == null || r.year == m.year;
            if (got == want && yearOk) {
              hit = m;
              break;
            }
          }
          if (hit != null) break;
        }
      }
      if (hit != null && ids.add(hit.id)) out.add(hit);
    }
    return out;
  }
}


/// An announced upcoming episode.
class NextAir {
  final DateTime date;
  final int? season;
  final int? episode;
  final String? name;
  const NextAir(this.date, {this.season, this.episode, this.name});

  static NextAir? fromJson(Map<String, dynamic> j) {
    final d = DateTime.tryParse('${j['air_date'] ?? ''}');
    if (d == null) return null;
    return NextAir(d, season: toInt(j['season']), episode: toInt(j['episode']), name: toStr(j['name']));
  }
}
