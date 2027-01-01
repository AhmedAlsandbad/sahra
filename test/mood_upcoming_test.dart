import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/moods.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/data/tmdb.dart';

void main() {
  test('a mood matches by genre or category name, skips watched movies, one copy per title', () {
    final d = Db.open(':memory:');
    d.raw.execute("INSERT INTO categories(kind, id, name, sort) VALUES('movie', '7', 'أفلام كوميدي', 0), ('movie', '8', 'Arabic Movies', 1)");
    d.raw.execute("INSERT INTO items(kind, id, name, category_id, rating, dkey) VALUES('movie', 1, 'Funny A', '7', 8, 'funny a|'), ('movie', 2, 'Funny A HD', '7', 7, 'funny a|'), ('movie', 3, 'Drama B', '8', 9, 'drama b|'), ('movie', 4, 'Funny C', '7', 6, 'funny c|')");
    d.raw.execute("INSERT INTO items(kind, id, name, genre, rating, dkey) VALUES('series', 10, 'Show', 'Comedy, Drama', 5, 'show|'), ('series', 11, 'Warehouse', 'Software', 5, 'warehouse|')");
    final laugh = moods.firstWhere((m) => m.id == 'laugh');
    final got = CatalogRepo(d).byGenreSpellings(laugh.spellings, exclude: {4});
    expect(got.map((m) => m.id), [1, 10]);
    final real = moods.firstWhere((m) => m.id == 'real');
    expect(CatalogRepo(d).byGenreSpellings(real.spellings), isEmpty);
    d.raw.dispose();
  });

  test('moods over a 30,000-title library stay quick', () {
    final d = Db.open(':memory:');
    d.raw.execute('BEGIN');
    final st = d.raw.prepare("INSERT INTO items(kind, id, name, genre, rating, dkey) VALUES(?, ?, ?, ?, ?, ?)");
    const g = ['Comedy', 'Action', 'Drama', 'Horror', 'Family', 'Romance'];
    for (var i = 0; i < 30000; i++) {
      st.execute([i.isEven ? 'movie' : 'series', i, 'T$i', g[i % g.length], (i % 100) / 10, 't$i|']);
    }
    st.dispose();
    d.raw.execute('COMMIT');
    final sw = Stopwatch()..start();
    for (final m in moods) {
      CatalogRepo(d).byGenreSpellings(m.spellings);
    }
    // ignore: avoid_print
    print('8 moods over 30000 titles: ${sw.elapsedMilliseconds}ms');
    expect(sw.elapsedMilliseconds, lessThan(3000));
    d.raw.dispose();
  });

  test('followed series come newest first, and an air date parses', () {
    final d = Db.open(':memory:');
    final p = ProgressRepo(d);
    for (final (id, sid, at) in [(1, 50, 1), (2, 60, 3), (3, 50, 2)]) {
      p.save(ProgressEntry(key: 'episode:$id', kind: 'episode', itemId: id, seriesId: sid, title: 'S', positionMs: 60000, durationMs: 100000, updatedAt: at));
    }
    expect(p.followedSeriesIds(), [60, 50]);
    final n = NextAir.fromJson({'air_date': '2027-01-09', 'season': 2, 'episode': 3});
    expect((n?.date, n?.season, n?.episode), (DateTime(2027, 1, 9), 2, 3));
    expect(NextAir.fromJson({'air_date': null}), isNull);
    d.raw.dispose();
  });
}
