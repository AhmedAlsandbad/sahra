import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/catalog_sync.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/ui/screens/details_series.dart';

MediaItem _show(int id, String name) =>
    MediaItem(kind: MediaKind.series, id: id, name: name);

void main() {
  test('a failing copy falls back to the next loadable copy, best first', () async {
    final versions = [_show(1, 'Show 4K'), _show(2, 'Show FHD'), _show(3, 'Show HD')];
    final tried = <int>[];
    final alt = await firstLoadableCopy(versions, 1, (v) async {
      tried.add(v.id);
      if (v.id == 2) throw Exception('server error');
      return v.id == 3;
    });
    expect(alt?.id, 3);
    expect(tried, [2, 3]);
  });

  test('no other copy loads: returns null and stops after max tries', () async {
    final versions = [for (var i = 1; i <= 6; i++) _show(i, 'Show $i')];
    var calls = 0;
    final alt = await firstLoadableCopy(versions, 1, (_) async {
      calls++;
      return false;
    }, max: 3);
    expect(alt, isNull);
    expect(calls, 3);
  });

  test('titles in a 4K or SD category take its quality unless tagged', () {
    final db = Db.open(':memory:');
    final d = db.raw;
    d.execute("INSERT INTO categories(kind, id, name, sort) VALUES('series', '10', 'SERIES 4K', 0)");
    d.execute("INSERT INTO categories(kind, id, name, sort) VALUES('series', '11', 'Arabic Series', 1)");
    d.execute("INSERT INTO categories(kind, id, name, sort) VALUES('movie', '12', 'Movies SD', 0)");
    void add(String kind, int id, String name, String cat) => d.execute(
        'INSERT INTO items(kind, id, name, category_id, q) VALUES(?, ?, ?, ?, ?)',
        [kind, id, name, cat, qualityOf(name)]);
    add('series', 1, 'Show A', '10');
    add('series', 2, 'Show B FHD', '10');
    add('series', 3, 'Show C', '11');
    add('movie', 4, 'Film D', '12');
    liftQualityFromCategories(d, ['series', 'movie']);
    int q(String kind, int id) =>
        d.select('SELECT q FROM items WHERE kind = ? AND id = ?', [kind, id]).first['q'] as int;
    expect(q('series', 1), 4);
    expect(q('series', 2), 3);
    expect(q('series', 3), 2);
    expect(q('movie', 4), 1);
    expect(hasQualityTag('Show B FHD'), isTrue);
    expect(hasQualityTag('Show A'), isFalse);
    d.dispose();
  });
}
