import 'dart:convert';

import '../core/db.dart';
import '../core/json_isolate.dart';
import '../core/normalize.dart';
import 'models.dart';

enum SortMode { recent, name, rating, year }

class CatalogRepo {
  final Db db;
  CatalogRepo(this.db);

  bool get isEmpty =>
      db.raw.select('SELECT 1 FROM items LIMIT 1').isEmpty;

  bool get isStale {
    final at = int.tryParse(db.getKv('synced_at') ?? '');
    if (at == null) return true;
    return DateTime.now().millisecondsSinceEpoch - at > const Duration(hours: 6).inMilliseconds;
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
  List<MediaItem> livePage({String filter = '', int limit = 160, MediaItem? after}) {
    final q = normalizeForSearch(filter);
    final where = StringBuffer("kind = 'live' AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0)");
    final args = <Object?>[q, q];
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

  int liveCount({String filter = ''}) {
    final q = normalizeForSearch(filter);
    final r = db.raw.select(
      "SELECT COUNT(*) AS n FROM items WHERE kind = 'live' AND (? = '' OR instr(COALESCE(norm, ''), ?) > 0)",
      [q, q],
    );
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
  }) {
    final hidden = hiddenCategoryIds.toList()..sort();
    // data_version bumps when another connection (the sync isolate)
    // commits, so it covers writes that land before the synced_at stamp.
    final dataVersion = db.raw.select('PRAGMA data_version').first.values.first;
    final key = '${db.getKv('synced_at')}|$dataVersion|${kind.key}|$categoryId|${hidden.join(',')}|${sort.name}';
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
      if (_browseCache.length >= 6) _browseCache.remove(_browseCache.keys.first);
      _browseCache[key] = entries;
    }
    final q = normalizeForSearch(filter);
    if (q.isEmpty) return [for (final e in entries) e.$1];
    return [for (final e in entries) if (e.$2.contains(q)) e.$1];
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

  MediaItem? item(MediaKind kind, int id) {
    final r = db.raw.select('SELECT * FROM items WHERE kind = ? AND id = ?', [kind.key, id]);
    return r.isEmpty ? null : MediaItem.fromRow(r.first);
  }

  /// First item of [kind] whose provider TMDB id is [tmdb].
  MediaItem? itemByTmdb(MediaKind kind, String tmdb) {
    final r = db.raw.select('SELECT * FROM items WHERE kind = ? AND tmdb = ? LIMIT 1', [kind.key, tmdb]);
    return r.isEmpty ? null : MediaItem.fromRow(r.first);
  }

  /// Global full-text search across live, movies and series.
  List<MediaItem> search(String query, {int limit = 300}) {
    final match = ftsQuery(query);
    if (match == null) return const [];
    try {
      return db.raw
          .select(
            'SELECT items.* FROM search '
            'JOIN items ON items.kind = search.kind AND items.id = search.ref '
            'WHERE search MATCH ? ORDER BY search.rank LIMIT ?',
            [match, limit],
          )
          .map(MediaItem.fromRow)
          .toList();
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

  List<MediaItem> favorites() => db.raw
      .select('SELECT items.* FROM favorites '
          'JOIN items ON items.kind = favorites.kind AND items.id = favorites.id '
          'ORDER BY favorites.added_at DESC')
      .map(MediaItem.fromRow)
      .toList();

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

  /// Returns fresh-enough cached details, otherwise fetches and stores them.
  /// Falls back to stale cache when offline. A stale entry is only decoded
  /// if the fetch fails (or returns something unusable) — the common
  /// stale-then-refetch path never pays the decode.
  Future<Map<String, dynamic>> details(
    String key,
    Future<Map<String, dynamic>> Function() fetch, {
    Duration maxAge = const Duration(hours: 24),
    bool Function(Map<String, dynamic>)? cacheUsable,
  }) async {
    final r = db.raw.select('SELECT json, fetched_at FROM details WHERE key = ?', [key]);
    final now = DateTime.now().millisecondsSinceEpoch;
    final isFresh = r.isNotEmpty &&
        now - (r.first['fetched_at'] as int) < maxAge.inMilliseconds;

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
      if (usable(hit)) return hit!;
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
      db.raw.execute(
        'INSERT INTO details(key, json, fetched_at) VALUES(?, ?, ?) '
        'ON CONFLICT(key) DO UPDATE SET json = excluded.json, fetched_at = excluded.fetched_at',
        [key, encoded, now],
      );
      _rememberDetails(key, fresh);
      _maybePruneDetails(now);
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
    for (final t in [
      'categories', 'items', 'search', 'details', 'favorites', 'progress',
      'epg', 'epg_fetch',
    ]) {
      db.raw.execute('DELETE FROM $t');
    }
    _detailsLru.clear();
  }
}
