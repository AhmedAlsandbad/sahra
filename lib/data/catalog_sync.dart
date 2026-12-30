import 'dart:isolate';

import 'package:sqlite3/sqlite3.dart';

import '../core/db.dart';
import '../core/normalize.dart';
import 'models.dart';
import 'xtream_api.dart';

/// Runs the full catalog download + indexing on a background isolate,
/// so the UI never blocks even with 50k+ titles.
Future<int> runCatalogSync(String dbPath, Account account) =>
    Isolate.run(() => CatalogSync(dbPath, account).run());

/// Fills the derived columns for catalogs synced by older versions,
/// in the background. Returns the number of rows updated.
Future<int> backfillDerived(String dbPath) => Isolate.run(() {
      final d = sqlite3.open(dbPath);
      Db.configure(d);
      Db.createSchema(d);
      var n = 0;
      try {
        final rows = d.select('SELECT kind, id, name, year FROM items WHERE dkey IS NULL');
        if (rows.isEmpty) return 0;
        d.execute('BEGIN IMMEDIATE');
        final up = d.prepare('UPDATE items SET title = ?, dkey = ?, q = ?, norm = ? WHERE kind = ? AND id = ?');
        for (final r in rows) {
          final name = r['name'] as String;
          up.execute([
            displayTitle(name),
            dedupeKeyOf(name, r['year'] as String?),
            qualityOf(name),
            normalizeForSearch(name),
            r['kind'],
            r['id'],
          ]);
          n++;
        }
        up.dispose();
        d.execute('COMMIT');
      } catch (_) {
        try {
          d.execute('ROLLBACK');
        } catch (_) {}
      } finally {
        d.dispose();
      }
      return n;
    });

class CatalogSync {
  final String dbPath;
  final Account account;
  final XtreamApi? _api;

  CatalogSync(this.dbPath, this.account, {XtreamApi? api}) : _api = api;

  /// Bump when the derived-column logic (title/dkey/q/norm) or row mapping
  /// changes: stored section hashes are keyed by it, so a bump forces one
  /// full rewrite instead of skipping sections built by the old logic.
  static const _derivedVersion = 3; // 2: quality from category names; 3: one search row per id

  static String _hashKey(String kind) => 'sync_hash_v$_derivedVersion\_$kind';

  /// Returns the number of indexed items.
  Future<int> run() async {
    final api = _api ?? XtreamApi(account);
    // Fetch all three sections concurrently; each reduces its decoded list
    // to compact rows as soon as it lands, so decoded JSON is freed section
    // by section instead of all three lists living until the write. The
    // raw-body hashes let unchanged sections skip the rewrite entirely —
    // providers often return a byte-identical catalog for days.
    Future<_Section> section(
        String kind, String catAction, String streamAction, _Section Function(List<dynamic>) reduce) async {
      final fetched = await Future.wait([api.listHashed(catAction), api.listHashed(streamAction)]);
      final reduced = reduce(fetched[1].list);
      return _Section(reduced.providerEmpty, uniqueRows(reduced.rows),
          kind: kind,
          categories: fetched[0].list,
          hash: '${fetched[0].hash}.${fetched[1].hash}');
    }

    final sections = await Future.wait([
      section('live', 'get_live_categories', 'get_live_streams', _liveRows),
      section('movie', 'get_vod_categories', 'get_vod_streams', _movieRows),
      section('series', 'get_series_categories', 'get_series', _seriesRows),
    ]);

    final d = sqlite3.open(dbPath);
    Db.configure(d);
    Db.createSchema(d);
    var count = 0;
    try {
      d.execute('BEGIN IMMEDIATE');
      final previous = {
        for (final row in d.select('SELECT kind, COUNT(*) AS n FROM items GROUP BY kind'))
          row['kind'] as String: row['n'] as int,
      };
      for (final s in sections) {
        // A reply with entries but none usable (no id or name) is as empty
        // as an empty one: keep the library rather than wipe the section.
        if ((previous[s.kind] ?? 0) > 0 && (s.providerEmpty || s.rows.isEmpty)) {
          throw XtreamException('Provider returned an empty section; the existing library was preserved');
        }
      }
      String? storedHash(String kind) {
        final r = d.select('SELECT v FROM kv WHERE k = ?', [_hashKey(kind)]);
        return r.isEmpty ? null : r.first['v'] as String?;
      }

      // A section is rewritten only when its payload changed. The row-count
      // guard covers a library wiped outside sync (hash present, items gone).
      final changed = [
        for (final s in sections)
          if (storedHash(s.kind) != s.hash || ((previous[s.kind] ?? 0) == 0 && s.rows.isNotEmpty)) s,
      ];
      count = sections
          .where((s) => !changed.contains(s))
          .fold(0, (sum, s) => sum + (previous[s.kind] ?? 0));
      if (changed.isEmpty) {
        d.execute('COMMIT');
        return count;
      }
      final kinds = [for (final s in changed) s.kind];
      final marks = List.filled(kinds.length, '?').join(', ');
      // Keep artwork when a temporary provider response omits it.
      d.execute('CREATE TEMP TABLE previous_art(kind TEXT, id INTEGER, icon TEXT, backdrop TEXT, PRIMARY KEY(kind, id))');
      d.execute(
          'INSERT INTO previous_art SELECT kind, id, icon, backdrop FROM items '
          "WHERE kind IN ($marks) AND (COALESCE(icon, '') != '' OR COALESCE(backdrop, '') != '')",
          kinds);
      d.execute('DELETE FROM categories WHERE kind IN ($marks)', kinds);
      d.execute('DELETE FROM items WHERE kind IN ($marks)', kinds);
      d.execute('DELETE FROM search WHERE kind IN ($marks)', kinds);

      final cat = d.prepare(
          'INSERT OR REPLACE INTO categories(kind, id, name, sort) VALUES(?, ?, ?, ?)');
      final item = d.prepare('INSERT OR REPLACE INTO items('
          'kind, id, name, icon, category_id, rating, added, ext, year, backdrop, tmdb, plot, genre, num, epg, '
          'title, dkey, q, norm) '
          'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)');
      final idx = d.prepare('INSERT INTO search(norm, kind, ref) VALUES(?, ?, ?)');

      void cats(String kind, List<dynamic> list) {
        var i = 0;
        for (final c in list) {
          if (c is! Map) continue;
          final id = toStr(c['category_id']);
          final name = toStr(c['category_name']);
          if (id == null || name == null) continue;
          cat.execute([kind, id, name, i++]);
        }
      }

      for (final s in changed) {
        cats(s.kind, s.categories);
        for (final row in s.rows) {
          item.execute(row);
          // row: kind, id, ..., norm (last column).
          idx.execute([row.last, row[0], row[1]]);
          count++;
        }
      }

      cat.dispose();
      item.dispose();
      idx.dispose();

      d.execute(
          "UPDATE items SET icon = (SELECT p.icon FROM previous_art p "
          "WHERE p.kind = items.kind AND p.id = items.id) "
          "WHERE kind IN ($marks) AND (icon IS NULL OR icon = '') AND EXISTS "
          "(SELECT 1 FROM previous_art p WHERE p.kind = items.kind AND p.id = items.id AND p.icon IS NOT NULL AND p.icon != '')",
          kinds);
      d.execute(
          "UPDATE items SET backdrop = (SELECT p.backdrop FROM previous_art p "
          "WHERE p.kind = items.kind AND p.id = items.id) "
          "WHERE kind IN ($marks) AND (backdrop IS NULL OR backdrop = '') AND EXISTS "
          "(SELECT 1 FROM previous_art p WHERE p.kind = items.kind AND p.id = items.id AND p.backdrop IS NOT NULL AND p.backdrop != '')",
          kinds);
      d.execute('DROP TABLE previous_art');
      liftQualityFromCategories(d, kinds);

      // Record the new section hashes in the same transaction as the
      // rewrite, so a crash can't leave a hash claiming data that isn't there.
      for (final s in changed) {
        d.execute(
          'INSERT INTO kv(k, v) VALUES(?, ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v',
          [_hashKey(s.kind), s.hash],
        );
      }
      d.execute('INSERT INTO search(search) VALUES(\'optimize\')');
      d.execute('COMMIT');
    } catch (e) {
      try {
        d.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    } finally {
      d.dispose();
    }
    return count;
  }

  /// Keeps the last row for each id, in first-seen order, so the search
  /// index gets one entry per item (items use INSERT OR REPLACE).
  static List<List<Object?>> uniqueRows(List<List<Object?>> rows) {
    final byId = <Object?, int>{};
    final out = <List<Object?>>[];
    for (final r in rows) {
      final at = byId[r[1]];
      if (at == null) {
        byId[r[1]] = out.length;
        out.add(r);
      } else {
        out[at] = r;
      }
    }
    return out;
  }

  static String? _catOf(Map m) {
    final c = toStr(m['category_id']);
    if (c != null) return c;
    final ids = m['category_ids'];
    if (ids is List && ids.isNotEmpty) return toStr(ids.first);
    return null;
  }

  /// One `items` row: kind, id, name, [rest] (icon, category_id, rating,
  /// added, ext, year, backdrop, tmdb, plot, genre, num, epg), then the
  /// derived title, dedupe key, quality and search form.
  static List<Object?> _row(String kind, int id, String name, List<Object?> rest) {
    final year = rest[5] as String?;
    return [
      kind, id, name, ...rest,
      displayTitle(name), dedupeKeyOf(name, year), qualityOf(name), normalizeForSearch(name),
    ];
  }

  static _Section _liveRows(List<dynamic> list) {
    final rows = <List<Object?>>[];
    for (final s in list) {
      if (s is! Map) continue;
      final id = toInt(s['stream_id']);
      final name = toStr(s['name']);
      if (id == null || name == null) continue;
      rows.add(_row('live', id, name, [
        toStr(s['stream_icon']),
        _catOf(s),
        0.0,
        toInt(s['added']) ?? 0,
        null,
        null,
        null,
        null,
        null,
        null,
        toInt(s['num']),
        toStr(s['epg_channel_id']),
      ]));
    }
    return _Section(list.isEmpty, rows);
  }

  static _Section _movieRows(List<dynamic> list) {
    final rows = <List<Object?>>[];
    for (final s in list) {
      if (s is! Map) continue;
      final id = toInt(s['stream_id']);
      final name = toStr(s['name']);
      if (id == null || name == null) continue;
      var rating = toDouble(s['rating']);
      if (rating == 0) rating = toDouble(s['rating_5based']) * 2;
      rows.add(_row('movie', id, name, [
        toStr(s['stream_icon']) ?? toStr(s['cover']) ?? toStr(s['cover_big']) ?? toStr(s['movie_image']),
        _catOf(s),
        rating,
        toInt(s['added']) ?? 0,
        toStr(s['container_extension']),
        extractYear(toStr(s['year'])) ?? extractYear(toStr(s['releaseDate'])) ?? extractYear(name),
        null,
        toStr(s['tmdb']) ?? toStr(s['tmdb_id']),
        null,
        null,
        toInt(s['num']),
        null,
      ]));
    }
    return _Section(list.isEmpty, rows);
  }

  static _Section _seriesRows(List<dynamic> list) {
    final rows = <List<Object?>>[];
    for (final s in list) {
      if (s is! Map) continue;
      final id = toInt(s['series_id']);
      final name = toStr(s['name']);
      if (id == null || name == null) continue;
      var rating = toDouble(s['rating']);
      if (rating == 0) rating = toDouble(s['rating_5based']) * 2;
      rows.add(_row('series', id, name, [
        toStr(s['cover']) ?? toStr(s['stream_icon']) ?? toStr(s['cover_big']),
        _catOf(s),
        rating,
        toInt(s['last_modified']) ?? 0,
        null,
        extractYear(toStr(s['year'])) ??
            extractYear(toStr(s['releaseDate'])) ??
            extractYear(toStr(s['release_date'])) ??
            extractYear(name),
        firstStr(s['backdrop_path']),
        toStr(s['tmdb']) ?? toStr(s['tmdb_id']),
        toStr(s['plot']),
        toStr(s['genre']),
        toInt(s['num']),
        null,
      ]));
    }
    return _Section(list.isEmpty, rows);
  }
}

/// A stream list reduced to `items` rows. [providerEmpty] reports whether
/// the provider's list itself was empty (before skipping malformed entries).
/// [hash] covers the raw category + stream bodies for the section.
class _Section {
  final bool providerEmpty;
  final List<List<Object?>> rows;
  final String kind;
  final List<dynamic> categories;
  final String hash;
  const _Section(this.providerEmpty, this.rows,
      {this.kind = '', this.categories = const [], this.hash = ''});
}

/// Many panels tag quality on the category ("SERIES 4K", "Movies FHD")
/// rather than on each title. Titles that carry no tag of their own take
/// the category's, so browse and the copy picker prefer the better copy.
void liftQualityFromCategories(Database d, List<String> kinds) {
  if (kinds.isEmpty) return;
  final marks = List.filled(kinds.length, '?').join(', ');
  final up = d.prepare('UPDATE items SET q = ? WHERE kind = ? AND id = ?');
  try {
    for (final c in d.select('SELECT kind, id, name FROM categories WHERE kind IN ($marks)', kinds)) {
      final name = c['name'] as String;
      if (!hasQualityTag(name)) continue;
      final q = qualityOf(name);
      if (q == 2) continue;
      final items = d.select(
          'SELECT id, name FROM items WHERE kind = ? AND category_id = ?', [c['kind'], c['id']]);
      for (final it in items) {
        if (hasQualityTag(it['name'] as String)) continue;
        up.execute([q, c['kind'], it['id']]);
      }
    }
  } finally {
    up.dispose();
  }
}
