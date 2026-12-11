import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('migration adds sort indexes to an old items table and queries use them', () {
    final raw = sqlite3.openInMemory();
    // Items table as created by versions before the derived columns.
    raw.execute('''CREATE TABLE items(
         kind TEXT NOT NULL, id INTEGER NOT NULL, name TEXT NOT NULL, icon TEXT,
         category_id TEXT, rating REAL NOT NULL DEFAULT 0, added INTEGER NOT NULL DEFAULT 0,
         ext TEXT, year TEXT, backdrop TEXT, tmdb TEXT, plot TEXT, genre TEXT, num INTEGER, epg TEXT,
         PRIMARY KEY(kind, id))''');
    Db.createSchema(raw);
    Db.createSchema(raw); // idempotent

    final indexes = raw
        .select("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'items'")
        .map((r) => r['name'] as String)
        .toSet();
    expect(indexes, containsAll(['items_name_sort', 'items_rating_sort', 'items_tmdb', 'items_dkey']));

    String plan(String orderBy) => raw
        .select("EXPLAIN QUERY PLAN SELECT id FROM items WHERE kind = 'movie' ORDER BY $orderBy")
        .map((r) => '${r['detail']}')
        .join('\n');
    expect(plan(Db.nameSortExpr), contains('items_name_sort'));
    expect(plan('${Db.ratingSortExpr} DESC, added DESC'), contains('items_rating_sort'));

    // The Trakt matching lookups (CatalogRepo.findByRef / itemByTmdb) must
    // use the point-lookup indexes instead of scanning items.
    String lookupPlan(String where) => raw
        .select("EXPLAIN QUERY PLAN SELECT id FROM items WHERE kind = 'movie' AND $where")
        .map((r) => '${r['detail']}')
        .join('\n');
    expect(lookupPlan("tmdb = '123'"), contains('items_tmdb'));
    expect(lookupPlan("dkey = 'movie|123'"), contains('items_dkey'));
    expect(raw.select('PRAGMA user_version').first['user_version'], Db.schemaVersion);
    raw.dispose();
  });

  Set<String> tables(Database d) => d
      .select("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")
      .map((r) => r['name'] as String)
      .toSet();

  int version(Database d) => d.select('PRAGMA user_version').first['user_version'] as int;

  String masterDump(Database d) => d
      .select('SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name')
      .map((r) => '${r['type']}|${r['name']}|${r['tbl_name']}|${r['sql']}')
      .join('\n');

  test('fresh full database is stamped; reopening a current one runs no DDL', () async {
    final dir = await Directory.systemTemp.createTemp('sahra_db_version');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/playlist.db';

    var db = Db.open(path);
    expect(version(db.raw), Db.schemaVersion);
    expect(tables(db.raw),
        containsAll(['kv', 'categories', 'items', 'search', 'details', 'progress', 'epg', 'favorites']));
    db.setKv('k', 'v');
    // Sabotage: if the next open re-ran DDL it would recreate this index.
    db.raw.execute('DROP INDEX items_dkey');
    final before = masterDump(db.raw);
    db.raw.dispose();

    db = Db.open(path);
    expect(version(db.raw), Db.schemaVersion);
    expect(masterDump(db.raw), before, reason: 'current version must skip schema DDL');
    expect(db.getKv('k'), 'v');
    db.raw.dispose();
  });

  test('existing version-0 database migrates once and keeps its rows', () {
    final raw = sqlite3.openInMemory();
    // Pre-derived-columns items + kv with data, user_version still 0,
    // exactly what an old install hands the first gated build.
    raw.execute('CREATE TABLE kv(k TEXT PRIMARY KEY, v TEXT)');
    raw.execute("INSERT INTO kv VALUES('locale', 'ar')");
    raw.execute('''CREATE TABLE items(
         kind TEXT NOT NULL, id INTEGER NOT NULL, name TEXT NOT NULL, icon TEXT,
         category_id TEXT, rating REAL NOT NULL DEFAULT 0, added INTEGER NOT NULL DEFAULT 0,
         ext TEXT, year TEXT, backdrop TEXT, tmdb TEXT, plot TEXT, genre TEXT, num INTEGER, epg TEXT,
         PRIMARY KEY(kind, id))''');
    raw.execute("INSERT INTO items(kind, id, name, tmdb) VALUES('movie', 7, 'Film', '42')");
    expect(version(raw), 0);

    Db.createSchema(raw);
    expect(version(raw), Db.schemaVersion);
    expect(raw.select("SELECT v FROM kv WHERE k = 'locale'").first['v'], 'ar');
    expect(raw.select('SELECT name, title, dkey FROM items WHERE id = 7').first['name'], 'Film');
    final indexes = raw
        .select("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'items'")
        .map((r) => r['name'] as String)
        .toSet();
    expect(indexes, containsAll(
        ['items_name_sort', 'items_rating_sort', 'items_tmdb', 'items_dkey', 'items_live_cat_order']));
    raw.dispose();
  });

  test('slim database gets kv only, its own stamp, and no DDL on reopen', () {
    final raw = sqlite3.openInMemory();
    Db.createSchema(raw, slim: true);
    expect(tables(raw), {'kv'});
    expect(version(raw), 1000 + Db.slimSchemaVersion);
    raw.execute("INSERT INTO kv VALUES('accounts', '[]')");
    raw.execute('DROP TABLE kv'); // sabotage: DDL would recreate it
    Db.createSchema(raw, slim: true);
    expect(tables(raw), isEmpty, reason: 'current slim version must skip schema DDL');
    raw.dispose();
  });

  test('crossing slim/full restamps and never drops existing tables', () {
    final raw = sqlite3.openInMemory();
    Db.createSchema(raw, slim: true);
    raw.execute("INSERT INTO kv VALUES('locale', 'en')");

    // Slim file opened as a playlist database: full schema must appear.
    Db.createSchema(raw);
    expect(version(raw), Db.schemaVersion);
    expect(tables(raw), containsAll(['kv', 'items', 'search', 'progress']));
    expect(raw.select("SELECT v FROM kv WHERE k = 'locale'").first['v'], 'en');

    // Full file opened slim (old global database): tables stay, stamp moves.
    Db.createSchema(raw, slim: true);
    expect(version(raw), 1000 + Db.slimSchemaVersion);
    expect(tables(raw), containsAll(['kv', 'items', 'search', 'progress']));
    expect(raw.select("SELECT v FROM kv WHERE k = 'locale'").first['v'], 'en');
    raw.dispose();
  });

  test('newer schema stamp is left alone on downgrade', () {
    final raw = sqlite3.openInMemory();
    raw.execute('PRAGMA user_version = 999');
    Db.createSchema(raw);
    expect(version(raw), 999);
    expect(tables(raw), isEmpty);

    raw.execute('PRAGMA user_version = 1999');
    Db.createSchema(raw, slim: true);
    expect(version(raw), 1999);
    expect(tables(raw), isEmpty);
    raw.dispose();
  });
}
