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

  /// Returns the number of indexed items.
  Future<int> run() async {
    final api = _api ?? XtreamApi(account);
    final results = await Future.wait([
      api.list('get_live_categories'),
      api.list('get_vod_categories'),
      api.list('get_series_categories'),
      api.list('get_live_streams'),
      api.list('get_vod_streams'),
      api.list('get_series'),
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
      for (final entry in [('live', 3), ('movie', 4), ('series', 5)]) {
        if ((previous[entry.$1] ?? 0) > 0 && results[entry.$2].isEmpty) {
          throw XtreamException('Provider returned an empty section; the existing library was preserved');
        }
      }
      // Keep artwork when a temporary provider response omits it.
      d.execute('CREATE TEMP TABLE previous_art(kind TEXT, id INTEGER, icon TEXT, backdrop TEXT, PRIMARY KEY(kind, id))');
      d.execute('INSERT INTO previous_art SELECT kind, id, icon, backdrop FROM items '
          "WHERE COALESCE(icon, '') != '' OR COALESCE(backdrop, '') != ''");
      d.execute('DELETE FROM categories');
      d.execute('DELETE FROM items');
      d.execute('DELETE FROM search');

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

      String? catOf(Map m) {
        final c = toStr(m['category_id']);
        if (c != null) return c;
        final ids = m['category_ids'];
        if (ids is List && ids.isNotEmpty) return toStr(ids.first);
        return null;
      }

      void add(String kind, int id, String name, List<Object?> rest) {
        final norm = normalizeForSearch(name);
        final year = rest[5] as String?;
        item.execute([
          kind, id, name, ...rest,
          displayTitle(name), dedupeKeyOf(name, year), qualityOf(name), norm,
        ]);
        idx.execute([norm, kind, id]);
        count++;
      }

      cats('live', results[0]);
      cats('movie', results[1]);
      cats('series', results[2]);

      for (final s in results[3]) {
        if (s is! Map) continue;
        final id = toInt(s['stream_id']);
        final name = toStr(s['name']);
        if (id == null || name == null) continue;
        add('live', id, name, [
          toStr(s['stream_icon']),
          catOf(s),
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
        ]);
      }

      for (final s in results[4]) {
        if (s is! Map) continue;
        final id = toInt(s['stream_id']);
        final name = toStr(s['name']);
        if (id == null || name == null) continue;
        var rating = toDouble(s['rating']);
        if (rating == 0) rating = toDouble(s['rating_5based']) * 2;
        add('movie', id, name, [
          toStr(s['stream_icon']) ?? toStr(s['cover']) ?? toStr(s['cover_big']) ?? toStr(s['movie_image']),
          catOf(s),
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
        ]);
      }

      for (final s in results[5]) {
        if (s is! Map) continue;
        final id = toInt(s['series_id']);
        final name = toStr(s['name']);
        if (id == null || name == null) continue;
        var rating = toDouble(s['rating']);
        if (rating == 0) rating = toDouble(s['rating_5based']) * 2;
        add('series', id, name, [
          toStr(s['cover']) ?? toStr(s['stream_icon']) ?? toStr(s['cover_big']),
          catOf(s),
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
        ]);
      }

      cat.dispose();
      item.dispose();
      idx.dispose();

      d.execute("UPDATE items SET icon = (SELECT p.icon FROM previous_art p "
          "WHERE p.kind = items.kind AND p.id = items.id) "
          "WHERE (icon IS NULL OR icon = '') AND EXISTS "
          "(SELECT 1 FROM previous_art p WHERE p.kind = items.kind AND p.id = items.id AND p.icon IS NOT NULL AND p.icon != '')");
      d.execute("UPDATE items SET backdrop = (SELECT p.backdrop FROM previous_art p "
          "WHERE p.kind = items.kind AND p.id = items.id) "
          "WHERE (backdrop IS NULL OR backdrop = '') AND EXISTS "
          "(SELECT 1 FROM previous_art p WHERE p.kind = items.kind AND p.id = items.id AND p.backdrop IS NOT NULL AND p.backdrop != '')");
      d.execute('DROP TABLE previous_art');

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
}
