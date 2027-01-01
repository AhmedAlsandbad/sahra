import 'dart:convert';

import '../core/db.dart';
import '../core/genres.dart';
import '../core/json_isolate.dart';
import '../core/normalize.dart';
import 'models.dart';

enum SortMode { recent, name, rating, year }

/// Browse filters (genre / decade / rating / unwatched / 4K), applied in
/// SQL before deduping so e.g. 4K-only keeps the 4K copy as representative.
class BrowseFilters {
  final Set<String> genres;
  final int? decade; // e.g. 2010
  final double? minRating;
  final bool unwatchedOnly;
  final bool fourKOnly;
  const BrowseFilters({
    this.genres = const {},
    this.decade,
    this.minRating,
    this.unwatchedOnly = false,
    this.fourKOnly = false,
  });

  bool get isEmpty =>
      genres.isEmpty && decade == null && minRating == null && !unwatchedOnly && !fourKOnly;
  int get activeCount =>
      genres.length +
      (decade != null ? 1 : 0) +
      (minRating != null ? 1 : 0) +
      (unwatchedOnly ? 1 : 0) +
      (fourKOnly ? 1 : 0);

  String get signature {
    final g = genres.toList()..sort();
    return '${g.join('+')}|$decade|$minRating|$unwatchedOnly|$fourKOnly';
  }

  BrowseFilters copyWith({
    Set<String>? genres,
    int? decade,
    bool clearDecade = false,
    double? minRating,
    bool clearRating = false,
    bool? unwatchedOnly,
    bool? fourKOnly,
  }) =>
      BrowseFilters(
        genres: genres ?? this.genres,
        decade: clearDecade ? null : (decade ?? this.decade),
        minRating: clearRating ? null : (minRating ?? this.minRating),
        unwatchedOnly: unwatchedOnly ?? this.unwatchedOnly,
        fourKOnly: fourKOnly ?? this.fourKOnly,
      );
}

class CatalogRepo {
  final Db db;
  CatalogRepo(this.db);

  bool get isEmpty =>
      db.raw.select('SELECT 1 FROM items LIMIT 1').isEmpty;

  /// A catalog older than this refreshes itself (while nothing is playing).
  static const staleAfter = Duration(hours: 6);

  bool get isStale {
    final at = syncedAt;
    if (at == null) return true;
    return DateTime.now().difference(at) > staleAfter;
  }

  DateTime? get syncedAt {
    final at = int.tryParse(db.getKv('synced_at') ?? '');
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  /// Categories in the user's order (Manage content), then the provider's
  /// order for the rest, with the user's renames applied.
  List<Category> categories(MediaKind kind) {
    final names = categoryNames(kind);
    final list = db.raw
        .select(
          'SELECT c.id, c.name FROM categories c '
          'WHERE c.kind = ? AND EXISTS (SELECT 1 FROM items i WHERE i.kind = c.kind AND i.category_id = c.id) '
          'ORDER BY c.sort',
          [kind.key],
        )
        .map((r) => Category(r['id'] as String, r['name'] as String, customName: names[r['id']]))
        .toList();
    final order = categoryOrder(kind);
    if (order.isEmpty) return list;
    final rank = {for (var i = 0; i < order.length; i++) order[i]: i};
    final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
    indexed.sort((a, b) {
      final ra = rank[a.$2.id] ?? (order.length + a.$1);
      final rb = rank[b.$2.id] ?? (order.length + b.$1);
      return ra.compareTo(rb);
    });
    return [for (final e in indexed) e.$2];
  }

  // ---------- manage content (per playlist) ----------

  List<String> categoryOrder(MediaKind kind) {
    final raw = db.getKv('cat_order:${kind.key}');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return const [];
    }
  }

  void setCategoryOrder(MediaKind kind, List<String> ids) =>
      db.setKv('cat_order:${kind.key}', ids.isEmpty ? null : jsonEncode(ids));

  Map<String, String> categoryNames(MediaKind kind) {
    final raw = db.getKv('cat_names:${kind.key}');
    if (raw == null) return const {};
    try {
      return Map<String, String>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return const {};
    }
  }

  /// Renames a category for display; an empty name restores the original.
  void renameCategory(MediaKind kind, String id, String? name) {
    final names = Map<String, String>.of(categoryNames(kind));
    if (name == null || name.trim().isEmpty) {
      names.remove(id);
    } else {
      names[id] = name.trim();
    }
    db.setKv('cat_names:${kind.key}', names.isEmpty ? null : jsonEncode(names));
  }

  Map<String, int> categoryCounts(MediaKind kind) => {
        for (final r in db.raw.select(
            'SELECT category_id AS c, COUNT(*) AS n FROM items WHERE kind = ? GROUP BY category_id',
            [kind.key]))
          if (r['c'] != null) (r['c'] as String): (r['n'] as int),
      };

  List<MediaItem> byIds(MediaKind kind, List<int> ids) {
    if (ids.isEmpty) return const [];
    final rows = db.raw.select(
        'SELECT * FROM items WHERE kind = ? AND id IN (${List.filled(ids.length, '?').join(',')})',
        [kind.key, ...ids]);
    final map = {for (final r in rows) r['id'] as int: MediaItem.fromRow(r)};
    return [for (final id in ids) if (map[id] != null) map[id]!];
  }

  Set<int> favoriteIds(MediaKind kind) => {
        for (final r in db.raw.select('SELECT id FROM favorites WHERE kind = ?', [kind.key])) r['id'] as int,
      };

  String _order(SortMode s, MediaKind kind) => switch (s) {
        SortMode.recent => kind == MediaKind.live ? 'num, name' : 'added DESC',
        SortMode.name => Db.nameSortExpr,
        SortMode.rating => '${Db.ratingSortExpr} DESC, added DESC',
        // Newest release year first; titles without a year go last.
        SortMode.year => '${Db.yearSortExpr} DESC, added DESC',
      };

  List<MediaItem> items(MediaKind kind,
      {String? categoryId, SortMode sort = SortMode.recent, int? limit}) {
    final where = StringBuffer('kind = ?');
    final args = <Object?>[kind.key];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    final lim = limit != null ? ' LIMIT $limit' : '';
    return db.raw
        .select('SELECT * FROM items WHERE $where ORDER BY ${_order(sort, kind)}$lim', args)
        .map(MediaItem.fromRow)
        .toList();
  }

  /// Bounded pages keep a very large live catalogue responsive.
  ///
  /// Keyset paging on (num, name, id): pass the last item of the previous
  /// page as [after] so later pages don't re-scan the skipped rows the way
  /// OFFSET does. SQLite sorts NULL nums first, which the cursor mirrors.
  List<MediaItem> livePage(
      {String filter = '', String? categoryId, int limit = 160, MediaItem? after}) {
    final q = normalizeForSearch(filter);
    final where = StringBuffer("kind = 'live' AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0)");
    final args = <Object?>[q, q];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    if (after != null) {
      final n = after.channelNum;
      if (n == null) {
        where.write(' AND (num IS NOT NULL OR name > ? OR (name = ? AND id > ?))');
        args.addAll([after.name, after.name, after.id]);
      } else {
        where.write(' AND (num > ? OR (num = ? AND (name > ? OR (name = ? AND id > ?))))');
        args.addAll([n, n, after.name, after.name, after.id]);
      }
    }
    args.add(limit);
    return db.raw
        .select('SELECT * FROM items WHERE $where ORDER BY num, name, id LIMIT ?', args)
        .map(MediaItem.fromRow)
        .toList();
  }

  /// Movies and series for [spellings] (genre names in any spelling),
  /// matched on the title's own genre or its category's name, best rated
  /// and newest first, one copy per title. [exclude] drops ids, e.g.
  /// watched movies.
  List<MediaItem> byGenreSpellings(List<String> spellings, {int limit = 40, Set<int> exclude = const {}}) {
    final terms = [for (final t in spellings) t.toLowerCase()];
    if (terms.isEmpty) return const [];
    final genre = [for (final _ in terms) "instr(lower(COALESCE(i.genre, '')), ?) > 0"];
    final catTerms = [for (final t in terms) if (t.length >= 4 || t.runes.any((r) => r > 127)) t];
    final cat = [for (final _ in catTerms) "instr(lower(COALESCE(c.name, '')), ?) > 0"];
    final rows = db.raw.select(
        'SELECT i.* FROM items i LEFT JOIN categories c ON c.kind = i.kind AND c.id = i.category_id '
        "WHERE i.kind IN ('movie', 'series') AND (${[...genre, ...cat].join(' OR ')}) "
        'ORDER BY i.rating DESC, i.added DESC LIMIT ?',
        [...terms, ...catTerms, limit * 4]);
    final seen = <String>{};
    final out = <MediaItem>[];
    for (final r in rows) {
      final m = MediaItem.fromRow(r);
      if (m.kind == MediaKind.movie && exclude.contains(m.id)) continue;
      if (!seen.add('${m.kind.key}|${m.dedupeKey}')) continue;
      out.add(m);
      if (out.length >= limit) break;
    }
    return out;
  }

  /// Every live channel (of [categoryId] when given), in list order.
  List<MediaItem> liveAll({String filter = '', String? categoryId}) {
    final q = normalizeForSearch(filter);
    return db.raw
        .select(
            "SELECT * FROM items WHERE kind = 'live' AND (? IS NULL OR category_id = ?) "
            "AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0) ORDER BY num, name, id",
            [categoryId, categoryId, q, q])
        .map(MediaItem.fromRow)
        .toList();
  }

  /// The channel with provider number [n], in [categoryId] when given, for
  /// typed channel numbers on rows not paged in yet.
  MediaItem? liveByNumber(int n, {String? categoryId, String filter = ''}) {
    final q = normalizeForSearch(filter);
    final rows = db.raw.select(
        "SELECT * FROM items WHERE kind = 'live' AND num = ? AND (? IS NULL OR category_id = ?) "
        "AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0) ORDER BY name, id LIMIT 1",
        [n, categoryId, categoryId, q, q]);
    return rows.isEmpty ? null : MediaItem.fromRow(rows.first);
  }

  int liveCount({String filter = '', String? categoryId}) {
    final q = normalizeForSearch(filter);
    final where = StringBuffer(
        "kind = 'live' AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0)");
    final args = <Object?>[q, q];
    if (categoryId != null) {
      where.write(' AND category_id = ?');
      args.add(categoryId);
    }
    final r = db.raw.select('SELECT COUNT(*) AS n FROM items WHERE $where', args);
    return r.first['n'] as int;
  }

  /// Cache of unfiltered [browseIds] results: (id, norm) pairs per scope.
  ///
  /// The dedupe representative depends on the scope (a folder keeps its own
  /// best copy even when a better copy lives in another folder; hidden
  /// folders are excluded before deduping) and on [SortMode] (quality ties
  /// keep the earliest copy in sort order), so a single precomputed
  /// representative flag cannot reproduce the semantics. Instead the
  /// window-function query runs once per scope and filter keystrokes reuse
  /// the cached pairs — [filter] was always applied to the chosen copies
  /// after deduping, so filtering the cache in Dart is identical.
  ///
  /// Items only change through catalog sync (which stamps `synced_at`
  /// before the UI reloads) or [clearAll]; the stamp is part of the key
  /// and [clearAll] drops the cache, so entries never outlive their data.
  final _browseCache = <String, List<(int, String)>>{};

  /// Ordered, de-duplicated ids of a Movies/Series folder, computed in SQL
  /// so the UI thread never materializes the whole catalogue.
  ///
  /// Mirrors [dedupeItems] over [items]: rows are ordered by [sort], each
  /// dedupe key keeps its highest-quality copy (ties: the earliest in sort
  /// order) at the position of the key's first row. [filter] is applied to
  /// the chosen copies, like filtering a deduped list in memory.
  /// [hiddenCategoryIds] drops items of those categories (items without a
  /// category are kept).
  List<int> browseIds(
    MediaKind kind, {
    String? categoryId,
    Iterable<String> hiddenCategoryIds = const [],
    SortMode sort = SortMode.recent,
    String filter = '',
    BrowseFilters filters = const BrowseFilters(),
  }) {
    final hidden = hiddenCategoryIds.toList()..sort();
    // data_version bumps when another connection (the sync isolate)
    // commits, so it covers writes that land before the synced_at stamp.
    // Unwatched depends on progress writes from this connection, which
    // data_version does not see; the caller reloads on progress changes
    // and the filter signature keeps filtered scopes apart.
    final dataVersion = db.raw.select('PRAGMA data_version').first.values.first;
    // Progress writes happen on this connection (invisible to
    // data_version), so unwatched scopes key on the progress watermark.
    final progressMark = filters.unwatchedOnly
        ? db.raw.select('SELECT COUNT(*) AS n, COALESCE(MAX(updated_at), 0) AS m FROM progress').first.values.join(':')
        : '';
    final key =
        '${db.getKv('synced_at')}|$dataVersion|$progressMark|${kind.key}|$categoryId|${hidden.join(',')}|${sort.name}|${filters.signature}';
    var entries = _browseCache[key];
    if (entries == null) {
      final where = StringBuffer('kind = ?');
      final args = <Object?>[kind.key];
      if (categoryId != null) {
        where.write(' AND category_id = ?');
        args.add(categoryId);
      }
      if (hidden.isNotEmpty) {
        where.write(' AND (category_id IS NULL OR category_id NOT IN (${List.filled(hidden.length, '?').join(',')}))');
        args.addAll(hidden);
      }
      if (filters.genres.isNotEmpty) {
        // Provider genre is a comma/slash list ("Action, Drama"); match
        // any spelling of any selected genre as a substring,
        // case-insensitively.
        final spellings = {for (final g in filters.genres) ...genreAliases(g)}.toList();
        where.write(
            " AND (${List.filled(spellings.length, "instr(lower(COALESCE(genre, '')), ?) > 0").join(' OR ')})");
        args.addAll(spellings);
      }
      if (filters.decade != null) {
        where.write(' AND CAST(NULLIF(year, \'\') AS INTEGER) BETWEEN ? AND ?');
        args.addAll([filters.decade, filters.decade! + 9]);
      }
      if (filters.minRating != null) {
        // Provider ratings are junk outside (0, 10); exclude those too.
        where.write(' AND rating >= ? AND rating < 10');
        args.add(filters.minRating);
      }
      if (filters.fourKOnly) where.write(' AND COALESCE(q, 2) = 4');
      if (filters.unwatchedOnly) {
        // Progress lives in the same DB: movies by item, series by any
        // watched episode.
        where.write(kind == MediaKind.series
            ? ' AND NOT EXISTS (SELECT 1 FROM progress p WHERE p.series_id = items.id AND p.watched = 1)'
            : " AND NOT EXISTS (SELECT 1 FROM progress p WHERE p.kind = 'movie' AND p.item_id = items.id AND p.watched = 1)");
      }
      entries = db.raw
          .select(
            'WITH base AS ('
            "SELECT id, COALESCE(dkey, 'id:' || id) AS k, COALESCE(q, 2) AS q, norm, "
            'ROW_NUMBER() OVER (ORDER BY ${_order(sort, kind)}, rowid) AS pos '
            'FROM items WHERE $where), '
            'ranked AS ('
            'SELECT id, norm, MIN(pos) OVER (PARTITION BY k) AS first_pos, '
            'ROW_NUMBER() OVER (PARTITION BY k ORDER BY q DESC, pos) AS rn '
            'FROM base) '
            'SELECT id, norm FROM ranked WHERE rn = 1 '
            'ORDER BY first_pos',
            args,
          )
          .map((r) => (r['id'] as int, (r['norm'] as String?) ?? ''))
          .toList();
      // Bound memory: a handful of scopes (All + current folder per kind,
      // a few sorts) covers real navigation; evict oldest first.
      if (_browseCache.length >= 12) _browseCache.remove(_browseCache.keys.first);
      _browseCache[key] = entries;
    }
    final q = normalizeForSearch(filter);
    if (q.isEmpty) return [for (final e in entries) e.$1];
    return [for (final e in entries) if (e.$2.contains(q)) e.$1];
  }

  final _genreCache = <String, List<(String, int)>>{};

  /// Top genres for [kind] by title count, split from the provider's
  /// comma/slash genre lists. Cached per catalog sync.
  List<(String, int)> topGenres(MediaKind kind, {int limit = 20}) {
    final key = '${db.getKv('synced_at')}|${kind.key}';
    final hit = _genreCache[key];
    if (hit != null) return hit;
    final counts = <String, int>{};
    for (final r in db.raw.select(
        "SELECT genre FROM items WHERE kind = ? AND genre IS NOT NULL AND genre != ''", [kind.key])) {
      for (final g in (r['genre'] as String).split(RegExp(r'[,/،]'))) {
        final name = genreKey(g);
        if (name.isNotEmpty) counts[name] = (counts[name] ?? 0) + 1;
      }
    }
    final sorted = counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final out = [for (final e in sorted.take(limit)) (e.key, e.value)];
    if (_genreCache.length >= 4) _genreCache.clear();
    _genreCache[key] = out;
    return out;
  }

  /// Loads [ids] in order with only the columns poster grids need (no plot,
  /// genre, backdrop or EPG id). Reload the full row with [item] before
  /// opening details.
  List<MediaItem> gridItems(MediaKind kind, List<int> ids) {
    if (ids.isEmpty) return const [];
    final rows = db.raw.select(
        'SELECT kind, id, name, icon, category_id, rating, added, ext, year, tmdb, title, dkey, q, norm, '
        'NULL AS backdrop, NULL AS plot, NULL AS genre, NULL AS num '
        'FROM items WHERE kind = ? AND id IN (${List.filled(ids.length, '?').join(',')})',
        [kind.key, ...ids]);
    final map = {for (final r in rows) r['id'] as int: MediaItem.fromRow(r)};
    return [for (final id in ids) if (map[id] != null) map[id]!];
  }

  List<MediaItem> recent(MediaKind kind, {int limit = 30}) =>
      items(kind, sort: SortMode.recent, limit: limit);

  MediaItem? featured() {
    final r = db.raw.select(
        "SELECT * FROM items WHERE kind = 'series' AND backdrop IS NOT NULL "
        'ORDER BY added DESC LIMIT 1');
    if (r.isNotEmpty) return MediaItem.fromRow(r.first);
    final m = recent(MediaKind.movie, limit: 1);
    return m.isEmpty ? null : m.first;
  }

  /// Finds a library title for an external reference (Trakt, TMDB): by
  /// TMDB id first, then by cleaned title + year, best quality copy.
  MediaItem? findByRef(MediaKind kind, {String? tmdb, required String title, String? year}) {
    if (tmdb != null && tmdb.isNotEmpty) {
      final r = db.raw.select('SELECT * FROM items WHERE kind = ? AND tmdb = ? ORDER BY q DESC LIMIT 1', [kind.key, tmdb]);
      if (r.isNotEmpty) return MediaItem.fromRow(r.first);
    }
    final norm = normalizeForSearch(displayTitle(title));
    if (norm.isEmpty) return null;
    var r = db.raw.select('SELECT * FROM items WHERE kind = ? AND dkey = ? ORDER BY q DESC LIMIT 1',
        [kind.key, '$norm|${year ?? ''}']);
    if (r.isEmpty) {
      r = db.raw.select('SELECT * FROM items WHERE kind = ? AND dkey LIKE ? ORDER BY q DESC LIMIT 1',
          [kind.key, '${norm.replaceAll('%', '').replaceAll('_', '')}|%']);
    }
    return r.isEmpty ? null : MediaItem.fromRow(r.first);
  }

  /// Other copies of a movie in this playlist (same clean title and year,
  /// e.g. HD and 4K), best quality first, the movie itself included.
  List<MediaItem> movieCopies(int id) => db.raw
      .select(
          "SELECT c.* FROM items m JOIN items c ON c.kind = 'movie' AND c.dkey = m.dkey "
          "WHERE m.kind = 'movie' AND m.id = ? AND COALESCE(m.dkey, '') NOT LIKE '|%' AND m.dkey != '' "
          'ORDER BY c.q DESC, c.id LIMIT 8',
          [id])
      .map(MediaItem.fromRow)
      .toList();

  MediaItem? item(MediaKind kind, int id) {
    final r = db.raw.select('SELECT * FROM items WHERE kind = ? AND id = ?', [kind.key, id]);
    return r.isEmpty ? null : MediaItem.fromRow(r.first);
  }

  /// First item of [kind] whose provider TMDB id is [tmdb].
  MediaItem? itemByTmdb(MediaKind kind, String tmdb) {
    final r = db.raw.select('SELECT * FROM items WHERE kind = ? AND tmdb = ? LIMIT 1', [kind.key, tmdb]);
    return r.isEmpty ? null : MediaItem.fromRow(r.first);
  }

  /// Global full-text search across live, movies and series (or one [kind]).
  ///
  /// Two-phase: rank only (kind, ref) pairs in the FTS table first, then
  /// hydrate just the winners with narrow columns. The old single query
  /// joined and materialized full `items.*` rows (plot included) for the
  /// whole ranked set before LIMIT could help, and callers that only wanted
  /// one kind filtered in Dart, wasting most of their result budget.
  ///
  /// Hydrated rows omit `plot`/`epg` (the heavy columns no search surface
  /// reads; details reload the full row via [item]) but keep backdrop,
  /// genre and channel number, which search cards and live rows use.
  ///
  /// A one-character first token (common while typing Arabic, where one
  /// letter is a meaningful prefix) matches a huge slice of the catalog, so
  /// its budget is capped at 60 best-ranked hits instead of [limit]; it
  /// still returns results, and typing a second character lifts the cap.
  List<MediaItem> search(String query, {int limit = 300, MediaKind? kind}) {
    final match = ftsQuery(query);
    if (match == null) return const [];
    final firstToken = normalizeForSearch(query).split(' ').first;
    final effectiveLimit =
        firstToken.runes.length < 2 && limit > 60 ? 60 : limit;
    try {
      final hits = db.raw.select(
        'SELECT kind, ref FROM search WHERE search MATCH ?'
        '${kind == null ? '' : ' AND kind = ?'} ORDER BY rank LIMIT ?',
        [match, if (kind != null) kind.key, effectiveLimit],
      );
      if (hits.isEmpty) return const [];
      // Hydrate per kind (ids are only unique within a kind), then restore
      // the FTS rank order across kinds.
      final byKind = <String, List<int>>{};
      for (final h in hits) {
        (byKind[h['kind'] as String] ??= []).add(h['ref'] as int);
      }
      final found = <String, MediaItem>{};
      for (final e in byKind.entries) {
        final rows = db.raw.select(
          'SELECT kind, id, name, icon, category_id, rating, added, ext, '
          'year, backdrop, tmdb, title, dkey, q, norm, genre, num, '
          'NULL AS plot '
          'FROM items WHERE kind = ? AND id IN '
          '(${List.filled(e.value.length, '?').join(',')})',
          [e.key, ...e.value],
        );
        for (final r in rows) {
          found['${r['kind']}:${r['id']}'] = MediaItem.fromRow(r);
        }
      }
      return [
        for (final h in hits)
          if (found['${h['kind']}:${h['ref']}'] != null)
            found['${h['kind']}:${h['ref']}']!,
      ];
    } catch (_) {
      return const [];
    }
  }

  // ---------- favorites ----------

  bool isFavorite(MediaKind kind, int id) => db.raw
      .select('SELECT 1 FROM favorites WHERE kind = ? AND id = ?', [kind.key, id])
      .isNotEmpty;

  bool toggleFavorite(MediaKind kind, int id) {
    if (isFavorite(kind, id)) {
      db.raw.execute('DELETE FROM favorites WHERE kind = ? AND id = ?', [kind.key, id]);
      return false;
    }
    db.raw.execute('INSERT INTO favorites(kind, id, added_at) VALUES(?, ?, ?)',
        [kind.key, id, DateTime.now().millisecondsSinceEpoch]);
    return true;
  }

  /// Adds to My List without toggling; returns true if it was added.
  bool addFavorite(MediaKind kind, int id) {
    if (isFavorite(kind, id)) return false;
    toggleFavorite(kind, id);
    return true;
  }

  /// Favourites, newest first, with only the columns rows/cards need (no
  /// backdrop, plot or genre — reload the full row with [item] for
  /// details). Pass [kind] to avoid materialising every kind just to
  /// filter in Dart, and [limit] to bound the result.
  List<MediaItem> favorites({MediaKind? kind, int? limit}) {
    final where = kind == null ? '' : 'WHERE favorites.kind = ?';
    final lim = limit == null ? '' : ' LIMIT $limit';
    return db.raw
        .select(
          'SELECT items.kind, items.id, items.name, items.icon, items.category_id, '
          'items.rating, items.added, items.ext, items.year, items.tmdb, items.num, '
          'items.title, items.dkey, items.q, items.norm, '
          'NULL AS backdrop, NULL AS plot, NULL AS genre '
          'FROM favorites '
          'JOIN items ON items.kind = favorites.kind AND items.id = favorites.id '
          '$where ORDER BY favorites.added_at DESC$lim',
          [if (kind != null) kind.key],
        )
        .map(MediaItem.fromRow)
        .toList();
  }

  // ---------- details cache ----------

  /// Parsed details kept in memory (most-recent last) so reopening a title
  /// page doesn't re-decode what can be a few hundred KB of episode JSON on
  /// the UI thread. Callers treat the maps as read-only.
  final Map<String, Map<String, dynamic>> _detailsLru = {};
  static const _detailsLruCap = 32;

  void _rememberDetails(String key, Map<String, dynamic> value) {
    _detailsLru.remove(key);
    _detailsLru[key] = value;
    while (_detailsLru.length > _detailsLruCap) {
      _detailsLru.remove(_detailsLru.keys.first);
    }
  }

  Map<String, dynamic>? cachedDetails(String key) {
    final hit = _detailsLru.remove(key);
    if (hit != null) {
      _detailsLru[key] = hit;
      return hit;
    }
    final r = db.raw.select('SELECT json FROM details WHERE key = ?', [key]);
    if (r.isEmpty) return null;
    try {
      final parsed =
          Map<String, dynamic>.from(jsonDecode(r.first['json'] as String) as Map);
      _rememberDetails(key, parsed);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// How long a confirmed-empty result (`_none`, `{}`, no episodes) is
  /// trusted. Empty answers are often a provider/TMDB hiccup rather than
  /// the truth, so they must never inherit the days-long TTL of a real
  /// payload — and entries cached that way by older builds expire on
  /// this TTL too, not on [details]' maxAge.
  static const negativeTtl = Duration(minutes: 15);

  final Map<String, Future<Map<String, dynamic>>> _detailsInFlight = {};

  static bool _isNegativeResult(Map<String, dynamic> value) =>
      value.isEmpty ||
      value['_none'] == true ||
      (value.containsKey('episodes') && parseEpisodes(value).isEmpty);

  static bool _looksNegativeJson(String json) {
    final j = json.trim();
    return j == '{}' ||
        j.contains('"_none":true') ||
        j.contains('"_none": true') ||
        j.contains('"episodes":[]') ||
        j.contains('"episodes": []') ||
        j.contains('"episodes":{}') ||
        j.contains('"episodes": {}');
  }

  /// Returns fresh-enough cached details, otherwise fetches and stores them.
  /// Falls back to stale cache when offline. A stale entry is only decoded
  /// if the fetch fails (or returns something unusable) — the common
  /// stale-then-refetch path never pays the decode.
  ///
  /// Concurrent calls for the same [key] share one fetch (hover prefetch
  /// racing the page open, two rows of the same show…); a joiner whose
  /// [cacheUsable] rejects the shared result still falls back to a usable
  /// cached copy. Transient fetch failures throw (and cache nothing) —
  /// only a confirmed-empty result is stored, and only for [negativeTtl].
  Future<Map<String, dynamic>> details(
    String key,
    Future<Map<String, dynamic>> Function() fetch, {
    Duration maxAge = const Duration(hours: 24),
    bool Function(Map<String, dynamic>)? cacheUsable,
  }) async {
    final pending = _detailsInFlight[key];
    if (pending != null) {
      final shared = await pending;
      if (cacheUsable != null && !cacheUsable(shared)) {
        final cached = cachedDetails(key);
        if (cached != null && cacheUsable(cached)) return cached;
      }
      return shared;
    }
    final result = _details(key, fetch, maxAge: maxAge, cacheUsable: cacheUsable);
    _detailsInFlight[key] = result;
    try {
      return await result;
    } finally {
      if (identical(_detailsInFlight[key], result)) _detailsInFlight.remove(key);
    }
  }

  Future<Map<String, dynamic>> _details(
    String key,
    Future<Map<String, dynamic>> Function() fetch, {
    required Duration maxAge,
    bool Function(Map<String, dynamic>)? cacheUsable,
  }) async {
    final r = db.raw.select('SELECT json, fetched_at FROM details WHERE key = ?', [key]);
    final now = DateTime.now().millisecondsSinceEpoch;
    final effectiveMaxAge = r.isNotEmpty && _looksNegativeJson(r.first['json'] as String)
        ? (maxAge < negativeTtl ? maxAge : negativeTtl)
        : maxAge;
    final isFresh = r.isNotEmpty &&
        now - (r.first['fetched_at'] as int) < effectiveMaxAge.inMilliseconds;

    Map<String, dynamic>? cached;
    var cacheLoaded = false;
    Future<Map<String, dynamic>?> loadCached() async {
      if (cacheLoaded) return cached;
      cacheLoaded = true;
      if (r.isEmpty) return null;
      final hit = _detailsLru[key];
      if (hit != null) return cached = hit;
      try {
        cached = Map<String, dynamic>.from(
            await decodeJsonAsync(r.first['json'] as String) as Map);
        _rememberDetails(key, cached!);
      } catch (_) {
        cached = null;
      }
      return cached;
    }

    bool usable(Map<String, dynamic>? value) =>
        value != null && (cacheUsable == null || cacheUsable(value));

    if (isFresh) {
      final hit = await loadCached();
      // The JSON peek above catches the common negative shapes without a
      // decode; this catches the rest (e.g. an episodes list whose
      // entries all fail to parse) once decoded.
      final negativeExpired = hit != null &&
          _isNegativeResult(hit) &&
          now - (r.first['fetched_at'] as int) >= negativeTtl.inMilliseconds;
      if (usable(hit) && !negativeExpired) return hit!;
    }
    try {
      final fresh = await fetch();
      // A temporarily empty or malformed provider response must not replace
      // a previously usable episode list.
      if (cacheUsable != null && !cacheUsable(fresh)) {
        final hit = await loadCached();
        if (usable(hit)) return hit!;
      }
      final encoded = await encodeJsonAsync(fresh);
      // Stamp at completion, not at fetch start: a slow provider must not
      // eat into the TTL. (Negative results need no backdating: the
      // freshness check above already caps their age at [negativeTtl].)
      final completedAt = DateTime.now().millisecondsSinceEpoch;
      db.raw.execute(
        'INSERT INTO details(key, json, fetched_at) VALUES(?, ?, ?) '
        'ON CONFLICT(key) DO UPDATE SET json = excluded.json, fetched_at = excluded.fetched_at',
        [key, encoded, completedAt],
      );
      _rememberDetails(key, fresh);
      _maybePruneDetails(completedAt);
      return fresh;
    } catch (e) {
      final hit = await loadCached();
      if (usable(hit)) return hit!;
      rethrow;
    }
  }

  /// Drops cached details not refreshed in 90 days; returns rows removed.
  /// Nothing else ever deletes from `details`, so without this the table
  /// (raw TMDB payloads included) grows for the life of the install.
  int pruneDetails({int? nowMs}) {
    final cutoff = (nowMs ?? DateTime.now().millisecondsSinceEpoch) -
        const Duration(days: 90).inMilliseconds;
    final count = db.raw
        .select('SELECT COUNT(*) AS c FROM details WHERE fetched_at < ?', [cutoff])
        .first['c'] as int;
    if (count > 0) {
      db.raw.execute('DELETE FROM details WHERE fetched_at < ?', [cutoff]);
      _detailsLru.clear();
    }
    return count;
  }

  /// Weekly opportunistic prune, piggybacking on a successful fetch so it
  /// never adds work to startup or a read path.
  void _maybePruneDetails(int nowMs) {
    final last = int.tryParse(db.getKv('details_pruned_at') ?? '') ?? 0;
    if (nowMs - last < const Duration(days: 7).inMilliseconds) return;
    db.setKv('details_pruned_at', '$nowMs');
    pruneDetails(nowMs: nowMs);
  }

  void clearAll() {
    _browseCache.clear();
    _genreCache.clear();
    for (final t in [
      'categories', 'items', 'search', 'details', 'favorites', 'progress',
      'epg', 'epg_fetch',
    ]) {
      db.raw.execute('DELETE FROM $t');
    }
    _detailsLru.clear();
    _detailsInFlight.clear();
  }
}
