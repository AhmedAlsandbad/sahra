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
    raw.dispose();
  });
}
