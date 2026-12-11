import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';

void main() {
  test('live keyset paging walks NULL nums and name/id ties in order', () {
    final db = Db.open(':memory:');
    var id = 0;
    void add(int? num, String name) {
      id++;
      db.raw.execute('INSERT INTO items(kind, id, name, num, norm) VALUES(?, ?, ?, ?, ?)',
          ['live', id, name, num, normalizeForSearch(name)]);
    }

    for (var i = 0; i < 7; i++) {
      add(null, i.isEven ? 'Same' : 'Other $i');
    }
    for (var i = 0; i < 40; i++) {
      add(i % 5, i % 3 == 0 ? 'Tie' : 'Ch $i');
    }
    final repo = CatalogRepo(db);
    final expected = db.raw
        .select("SELECT id FROM items WHERE kind = 'live' ORDER BY num, name, id")
        .map((r) => r['id'] as int)
        .toList();

    for (final size in [1, 3, 10, 100]) {
      final got = <int>[];
      MediaItem? after;
      while (true) {
        final page = repo.livePage(limit: size, after: after);
        if (page.isEmpty) break;
        got.addAll(page.map((e) => e.id));
        after = page.last;
      }
      expect(got, expected, reason: 'page size $size');
    }

    final filtered = <int>[];
    MediaItem? after;
    while (true) {
      final page = repo.livePage(filter: 'tie', limit: 2, after: after);
      if (page.isEmpty) break;
      filtered.addAll(page.map((e) => e.id));
      after = page.last;
    }
    expect(filtered.length, repo.liveCount(filter: 'tie'));
    db.raw.dispose();
  });

  test('browseIds matches in-memory dedupe for every sort, hidden folders and filter', () {
    final db = Db.open(':memory:');
    // Distinct sort keys per row keep the reference order unambiguous.
    var id = 0;
    for (var g = 0; g < 60; g++) {
      final copies = 1 + g % 3;
      for (var c = 0; c < copies; c++) {
        id++;
        final quality = [2, 3, 4, 1, 3][(g + c) % 5];
        final name = 'Title $g copy $c';
        db.raw.execute(
          'INSERT INTO items(kind, id, name, category_id, rating, added, title, dkey, q, norm) '
          'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            'movie',
            id,
            name,
            g % 4 == 0 ? null : 'c${g % 3}',
            (id * 37 % 23) / 2.5,
            1000 + (id * 7919) % 997,
            'T${(id * 31) % 211} $g $c',
            'k$g',
            quality,
            normalizeForSearch(name),
          ],
        );
      }
    }
    final repo = CatalogRepo(db);

    List<int> reference(SortMode sort, {String? categoryId, Set<String> hidden = const {}, String filter = ''}) {
      final f = normalizeForSearch(filter);
      final deduped = dedupeItems(repo
          .items(MediaKind.movie, categoryId: categoryId, sort: sort)
          .where((m) => m.categoryId == null || !hidden.contains(m.categoryId)));
      return [for (final m in deduped) if (f.isEmpty || m.norm.contains(f)) m.id];
    }

    for (final sort in SortMode.values) {
      expect(repo.browseIds(MediaKind.movie, sort: sort), reference(sort), reason: '$sort');
      expect(repo.browseIds(MediaKind.movie, sort: sort, categoryId: 'c1'), reference(sort, categoryId: 'c1'),
          reason: '$sort folder');
      expect(repo.browseIds(MediaKind.movie, sort: sort, hiddenCategoryIds: ['c2']),
          reference(sort, hidden: {'c2'}), reason: '$sort hidden');
      expect(repo.browseIds(MediaKind.movie, sort: sort, filter: 'Title 1'), reference(sort, filter: 'Title 1'),
          reason: '$sort filter');
      expect(repo.browseIds(MediaKind.movie, sort: sort, filter: 'copy 2'), reference(sort, filter: 'copy 2'),
          reason: '$sort filter after dedupe');
    }

    final ids = repo.browseIds(MediaKind.movie, sort: SortMode.name);
    final page = repo.gridItems(MediaKind.movie, ids.sublist(0, 10));
    expect(page.map((e) => e.id), ids.sublist(0, 10));
    expect(page.first.plot, isNull);
    db.raw.dispose();
  });

  test('live category paging stays in folder, filters in SQL, counts match', () {
    final db = Db.open(':memory:');
    var id = 0;
    void add(String cat, int? num, String name) {
      id++;
      db.raw.execute(
          'INSERT INTO items(kind, id, name, category_id, num, norm) VALUES(?, ?, ?, ?, ?, ?)',
          ['live', id, name, cat, num, normalizeForSearch(name)]);
    }

    for (var i = 0; i < 50; i++) {
      add('sports', i % 7, i % 4 == 0 ? 'beIN $i' : 'Sport $i');
      add('news', i, 'News $i');
    }
    final repo = CatalogRepo(db);
    final expected = db.raw
        .select("SELECT id FROM items WHERE kind = 'live' AND category_id = 'sports' "
            'ORDER BY num, name, id')
        .map((r) => r['id'] as int)
        .toList();
    expect(repo.liveCount(categoryId: 'sports'), 50);
    expect(repo.liveCount(), 100);

    for (final size in [1, 7, 160]) {
      final got = <int>[];
      MediaItem? after;
      while (true) {
        final page = repo.livePage(categoryId: 'sports', limit: size, after: after);
        if (page.isEmpty) break;
        expect(page.every((m) => m.categoryId == 'sports'), isTrue);
        got.addAll(page.map((e) => e.id));
        after = page.last;
      }
      expect(got, expected, reason: 'page size $size');
    }

    final filtered = repo.livePage(categoryId: 'sports', filter: 'bein', limit: 100);
    expect(filtered.length, repo.liveCount(categoryId: 'sports', filter: 'bein'));
    expect(filtered.every((m) => m.name.contains('beIN')), isTrue);
    expect(repo.livePage(categoryId: 'news', filter: 'bein'), isEmpty);
    db.raw.dispose();
  });

  test('favorites filters by kind, limits, and skips heavy columns', () {
    final db = Db.open(':memory:');
    void add(String kind, int id, String name) {
      db.raw.execute(
          'INSERT INTO items(kind, id, name, backdrop, plot, genre, norm) VALUES(?, ?, ?, ?, ?, ?, ?)',
          [kind, id, name, 'b.jpg', 'plot', 'Drama', normalizeForSearch(name)]);
      db.raw.execute('INSERT INTO favorites(kind, id, added_at) VALUES(?, ?, ?)', [kind, id, id]);
    }

    add('live', 1, 'Channel One');
    add('movie', 2, 'Film');
    add('live', 3, 'Channel Two');
    add('series', 4, 'Show');
    final repo = CatalogRepo(db);

    expect(repo.favorites().map((m) => m.id), [4, 3, 2, 1]);
    expect(repo.favorites(kind: MediaKind.live).map((m) => m.id), [3, 1]);
    expect(repo.favorites(limit: 2).map((m) => m.id), [4, 3]);
    expect(repo.favorites(kind: MediaKind.live, limit: 1).single.id, 3);
    final fav = repo.favorites().first;
    expect(fav.backdrop, isNull);
    expect(fav.plot, isNull);
    expect(fav.genre, isNull);
    db.raw.dispose();
  });

  test('group carry pulls boundary variants in; later pages merge, not split', () {
    MediaItem ch(int id, String name) =>
        MediaItem(kind: MediaKind.live, id: id, name: name, channelNum: id);
    final loaded = [ch(1, 'MBC 1 HD'), ch(2, 'Other HD')];
    // Variant of a loaded channel two rows past the boundary, with an
    // unrelated row in between that must come along (prefix carry).
    final lookahead = [ch(3, 'Filler'), ch(4, 'MBC 1 4K'), ch(5, 'Far Away')];
    expect(groupCarryCount(loaded, lookahead), 2);
    expect(groupCarryCount(loaded, [ch(6, 'Nope'), ch(7, 'Nada')]), 0);
    expect(groupCarryCount(loaded, const []), 0);

    // With the carry applied the group is whole on the first page...
    final carried = groupChannels([...loaded, ...lookahead.take(2)]);
    final mbc = carried.where((g) => g.primary.name.startsWith('MBC')).toList();
    expect(mbc.length, 1);
    expect(mbc.single.variants.map((v) => v.id), [4, 1]); // best quality first

    // ...and a variant beyond the lookahead window still merges into the
    // same card once its page loads, instead of duplicating it.
    final merged = groupChannels([...loaded, ch(8, 'Filler 2'), ch(9, 'MBC 1 SD')]);
    expect(merged.where((g) => g.primary.name.startsWith('MBC')).length, 1);
    expect(merged.first.variants.map((v) => v.id), [1, 9]);
  });
}
