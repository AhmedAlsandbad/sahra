import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/db.dart';
import '../core/normalize.dart';
import 'catalog_repo.dart';
import 'models.dart';

class CastMember {
  final String name;
  final String? character;
  final String? photo;
  const CastMember(this.name, this.character, this.photo);
}

class TmdbRef {
  final int id;
  final String title;
  final String? originalTitle;
  final String? year;
  const TmdbRef(this.id, this.title, this.originalTitle, this.year);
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
    this.cast = const [],
    this.related = const [],
  });
}

/// TMDB enrichment: HD art, title logos, cast photos and recommendations.
/// Optional — only active once the user pastes a free API key.
class TmdbService {
  final Db db;
  final CatalogRepo catalog;
  final http.Client _client = http.Client();

  TmdbService(this.db, this.catalog);

  static const _base = 'https://api.themoviedb.org/3';
  static String img(String path, [String size = 'w780']) => 'https://image.tmdb.org/t/p/$size$path';

  String? get apiKey => db.getKv('tmdb_key');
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
    if (r.statusCode != 200) return null;
    return jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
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
      final raw = await catalog.details('tmdb:$type:$cacheKey:$language', () async {
        var id = toInt(tmdbId);
        if (id == null || id <= 0) id = await _findId(type, title, year);
        if (id == null) return <String, dynamic>{'_none': true};
        final j = await _get('/$type/$id', {
          'language': language == 'ar' ? 'ar' : 'en-US',
          'append_to_response': 'credits,recommendations,similar,images',
          'include_image_language': '$language,en,null',
        });
        return j ?? <String, dynamic>{'_none': true};
      }, maxAge: const Duration(days: 7));
      if (raw['_none'] == true) return null;
      return _parse(raw, type, language);
    } catch (_) {
      return null;
    }
  }

  TmdbInfo _parse(Map<String, dynamic> j, String type, String language) {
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
        cast.add(CastMember(name, toStr(c['character']), p == null ? null : img(p, 'w185')));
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
    final runtime = toInt(j['runtime']) ??
        (j['episode_run_time'] is List && (j['episode_run_time'] as List).isNotEmpty
            ? toInt((j['episode_run_time'] as List).first)
            : null);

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
      cast: cast,
      related: related,
    );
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
          final cands = catalog.search(t, limit: 12).where((m) => m.kind == kind);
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
