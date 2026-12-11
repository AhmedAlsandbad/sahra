import 'package:sqlite3/sqlite3.dart';

/// Thin wrapper over a synchronous SQLite connection.
/// Synchronous writes are deliberate: watch progress is persisted
/// instantly, even while the player is being torn down.
class Db {
  final Database raw;
  final String path;

  Db._(this.raw, this.path);

  static Db open(String path) {
    final d = sqlite3.open(path);
    configure(d);
    createSchema(d);
    return Db._(d, path);
  }

  static void configure(Database d) {
    d.execute('PRAGMA journal_mode=WAL');
    d.execute('PRAGMA synchronous=NORMAL');
    d.execute('PRAGMA busy_timeout=10000');
    d.execute('PRAGMA temp_store=MEMORY');
    // 64 MiB page cache + memory-mapped reads: catalog queries and the sync
    // rewrite touch far more than SQLite's 2 MiB default cache.
    d.execute('PRAGMA cache_size=-64000');
    d.execute('PRAGMA mmap_size=268435456');
  }

  /// Sort expressions shared with CatalogRepo's ORDER BY clauses. The
  /// expression indexes below only help if these match exactly.
  static const nameSortExpr = 'COALESCE(title, name) COLLATE NOCASE';
  static const ratingSortExpr = 'CASE WHEN rating > 0 AND rating < 10 THEN rating ELSE 0 END';
  static const yearSortExpr = "CAST(NULLIF(year, '') AS INTEGER)";

  static const _schema = <String>[
    '''CREATE TABLE IF NOT EXISTS kv(
         k TEXT PRIMARY KEY,
         v TEXT)''',
    '''CREATE TABLE IF NOT EXISTS categories(
         kind TEXT NOT NULL,
         id TEXT NOT NULL,
         name TEXT NOT NULL,
         sort INTEGER NOT NULL DEFAULT 0,
         PRIMARY KEY(kind, id))''',
    '''CREATE TABLE IF NOT EXISTS items(
         kind TEXT NOT NULL,
         id INTEGER NOT NULL,
         name TEXT NOT NULL,
         icon TEXT,
         category_id TEXT,
         rating REAL NOT NULL DEFAULT 0,
         added INTEGER NOT NULL DEFAULT 0,
         ext TEXT,
         year TEXT,
         backdrop TEXT,
         tmdb TEXT,
         plot TEXT,
         genre TEXT,
         num INTEGER,
         epg TEXT,
         PRIMARY KEY(kind, id))''',
    'CREATE INDEX IF NOT EXISTS items_cat ON items(kind, category_id)',
    'CREATE INDEX IF NOT EXISTS items_added ON items(kind, added DESC)',
    'CREATE INDEX IF NOT EXISTS items_live_order ON items(kind, num, name, id)',
    '''CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(
         norm,
         kind UNINDEXED,
         ref UNINDEXED,
         tokenize = 'unicode61 remove_diacritics 2')''',
    '''CREATE TABLE IF NOT EXISTS details(
         key TEXT PRIMARY KEY,
         json TEXT NOT NULL,
         fetched_at INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS progress(
         key TEXT PRIMARY KEY,
         kind TEXT NOT NULL,
         item_id INTEGER NOT NULL,
         series_id INTEGER,
         season INTEGER,
         episode INTEGER,
         title TEXT NOT NULL,
         subtitle TEXT,
         image TEXT,
         ext TEXT,
         position_ms INTEGER NOT NULL DEFAULT 0,
         duration_ms INTEGER NOT NULL DEFAULT 0,
         watched INTEGER NOT NULL DEFAULT 0,
         queued INTEGER NOT NULL DEFAULT 0,
         updated_at INTEGER NOT NULL)''',
    'CREATE INDEX IF NOT EXISTS progress_recent ON progress(updated_at DESC)',
    'CREATE INDEX IF NOT EXISTS progress_series ON progress(series_id)',
    '''CREATE TABLE IF NOT EXISTS epg(
         stream_id INTEGER NOT NULL,
         start INTEGER NOT NULL,
         stop INTEGER NOT NULL,
         title TEXT NOT NULL,
         descr TEXT,
         norm TEXT NOT NULL,
         PRIMARY KEY(stream_id, start))''',
    'CREATE INDEX IF NOT EXISTS epg_time ON epg(start, stop)',
    '''CREATE TABLE IF NOT EXISTS epg_fetch(
         stream_id INTEGER PRIMARY KEY,
         fetched_at INTEGER NOT NULL)''',
    '''CREATE TABLE IF NOT EXISTS favorites(
         kind TEXT NOT NULL,
         id INTEGER NOT NULL,
         added_at INTEGER NOT NULL,
         PRIMARY KEY(kind, id))''',
  ];

  static void createSchema(Database d) {
    for (final stmt in _schema) {
      d.execute(stmt);
    }
    _migrate(d);
  }

  /// Derived columns (clean title, dedupe key, quality, search form) are
  /// computed once at sync time so lists never run regexes on the UI thread.
  static void _migrate(Database d) {
    final cols = d.select('PRAGMA table_info(items)').map((r) => r['name'] as String).toSet();
    for (final c in const ['title TEXT', 'dkey TEXT', 'q INTEGER', 'norm TEXT']) {
      if (!cols.contains(c.split(' ').first)) d.execute('ALTER TABLE items ADD COLUMN $c');
    }
    // Expression indexes for the Name / Rating sorts. They live here, after
    // the column migration, because `title` is a migrated column; IF NOT
    // EXISTS makes this a one-time build for existing installs.
    d.execute('CREATE INDEX IF NOT EXISTS items_name_sort ON items(kind, $nameSortExpr)');
    d.execute('CREATE INDEX IF NOT EXISTS items_rating_sort ON items(kind, $ratingSortExpr DESC, added DESC)');
    // Point lookups by TMDB id / dedupe key (CatalogRepo.findByRef,
    // itemByTmdb) run once per Trakt watchlist/playback entry on the UI
    // thread; without these each one scans the whole items table. The tmdb
    // index is partial because most rows have no TMDB id. dkey is a
    // migrated column, so both live here rather than in _schema.
    d.execute('CREATE INDEX IF NOT EXISTS items_tmdb ON items(kind, tmdb) WHERE tmdb IS NOT NULL');
    d.execute('CREATE INDEX IF NOT EXISTS items_dkey ON items(kind, dkey)');
    d.execute('CREATE INDEX IF NOT EXISTS items_year_sort ON items(kind, $yearSortExpr DESC, added DESC)');
    // Live category pages keyset-page in (num, name, id) order within one
    // folder; items_cat alone would still sort the whole folder per page.
    d.execute('CREATE INDEX IF NOT EXISTS items_live_cat_order '
        'ON items(kind, category_id, num, name, id)');
  }

  String? getKv(String k) {
    final r = raw.select('SELECT v FROM kv WHERE k = ?', [k]);
    return r.isEmpty ? null : r.first['v'] as String?;
  }

  /// Existence check that doesn't load the value — some kv values are large
  /// cached JSON snapshots. Equivalent to `getKv(k) != null` because setKv
  /// deletes the row instead of storing a null.
  bool hasKv(String k) {
    return raw.select('SELECT 1 FROM kv WHERE k = ? LIMIT 1', [k]).isNotEmpty;
  }

  void setKv(String k, String? v) {
    if (v == null) {
      raw.execute('DELETE FROM kv WHERE k = ?', [k]);
    } else {
      raw.execute(
        'INSERT INTO kv(k, v) VALUES(?, ?) '
        'ON CONFLICT(k) DO UPDATE SET v = excluded.v',
        [k, v],
      );
    }
  }
}
