import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/epg_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/state/window_state.dart';

void main() {
  ProgressEntry movie(int id, int pos, {int at = 1}) => ProgressEntry(
      key: 'movie:$id', kind: 'movie', itemId: id, title: 'M$id', positionMs: pos, durationMs: 6000000, updatedAt: at);

  test('removing from Continue Watching keeps history and the stopping point', () {
    final d = Db.open(':memory:');
    final p = ProgressRepo(d);
    p.save(movie(1, 600000));
    p.hide('movie:1');
    expect(p.continueWatching(), isEmpty);
    expect(p.history().single.positionMs, 600000);
    p.save(movie(1, 700000, at: 2)); // playing again brings it back
    expect(p.continueWatching().single.itemId, 1);
    p.clearContinueWatching();
    expect(p.continueWatching(), isEmpty);
    expect(p.get('movie:1')?.positionMs, 700000);
    d.raw.dispose();
  });

  test('a movie lists its other quality copies, best first', () {
    final d = Db.open(':memory:');
    for (final (id, q) in [(1, 1), (2, 3), (3, 2)]) {
      d.raw.execute("INSERT INTO items(kind, id, name, dkey, q) VALUES('movie', ?, 'Dune', 'dune|2021', ?)", [id, q]);
    }
    d.raw.execute("INSERT INTO items(kind, id, name, dkey, q) VALUES('movie', 9, 'Dune', 'dune|1984', 3)");
    expect(CatalogRepo(d).movieCopies(1).map((m) => m.id), [2, 3, 1]);
    d.raw.dispose();
  });

  test('a window saved on an unplugged screen comes back on the main one', () {
    const main = Rect.fromLTWH(0, 0, 1440, 900);
    const onMain = Rect.fromLTWH(100, 100, 1000, 700);
    expect(WindowStateKeeper.placeOnScreens(onMain, [main]), onMain);
    final moved = WindowStateKeeper.placeOnScreens(const Rect.fromLTWH(2000, 100, 1000, 700), [main]);
    expect(main.contains(moved.topLeft) && main.contains(moved.bottomRight - const Offset(1, 1)), isTrue);
  });

  test('the now/next memo still finds a programme starting later in the minute', () {
    final d = Db.open(':memory:');
    final base = DateTime(2026, 12, 31, 12);
    d.raw.execute('INSERT INTO epg(stream_id, start, stop, title, norm) VALUES(1, ?, ?, ?, ?)', [
      base.add(const Duration(seconds: 80)).millisecondsSinceEpoch,
      base.add(const Duration(minutes: 30)).millisecondsSinceEpoch,
      'News',
      'news',
    ]);
    final repo = EpgRepo(d);
    final a = base.add(const Duration(seconds: 1));
    expect(repo.forChannel(1, a, a.add(const Duration(minutes: 1))), isEmpty);
    final b = base.add(const Duration(seconds: 50));
    expect(repo.forChannel(1, b, b.add(const Duration(minutes: 1))).single.title, 'News');
    d.raw.dispose();
  });
}
