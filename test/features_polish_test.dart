import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/backup.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/epg_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/state/window_state.dart';
import 'package:sahra/ui/screens/player.dart' show fallbackCopy;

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

  ProgressEntry ep(int id, int episode, int at) => ProgressEntry(
      key: 'episode:$id', kind: 'episode', itemId: id, seriesId: 50, season: 1, episode: episode,
      title: 'Show', positionMs: 600000, durationMs: 2400000, updatedAt: at);

  test('removing a series takes all its episodes off Continue Watching', () {
    final d = Db.open(':memory:');
    final p = ProgressRepo(d);
    p.save(ep(1, 1, 1));
    p.save(ep(2, 2, 2));
    p.hide('episode:2');
    expect(p.continueWatching().single.itemId, 1); // episode only: the older one shows
    p.hideSeries(50);
    expect(p.continueWatching(), isEmpty);
    expect(p.history().length, 2);
    d.raw.dispose();
  });

  test('history pages, filters and searches', () {
    final d = Db.open(':memory:');
    final p = ProgressRepo(d);
    for (var i = 0; i < 303; i++) {
      p.save(movie(i, 600000, at: i + 1));
    }
    p.save(ep(1000, 1, 5000));
    expect(p.history(limit: 300).length, 300);
    expect(p.history(limit: 300, offset: 300).length, 4);
    expect(p.history(kind: 'episode').single.itemId, 1000);
    expect(p.history(query: 'm12').map((e) => e.itemId).toSet(), {12, 120, 121, 122, 123, 124, 125, 126, 127, 128, 129});
    d.raw.dispose();
  });

  test('a backup keeps what was hidden, and an old backup still restores', () {
    final src = Db.open(':memory:'), dst = Db.open(':memory:'), g = Db.open(':memory:');
    const home = AccountInfo(id: 'a', name: 'Home', server: 'http://x', username: 'u');
    ProgressRepo(src).save(movie(1, 600000));
    ProgressRepo(src).hide('movie:1');
    final backup = buildBackup(global: g, playlists: [(home, src)]);
    restoreBackup(backup, global: g, saved: [home], open: (_) => dst);
    expect(ProgressRepo(dst).continueWatching(), isEmpty);
    expect(ProgressRepo(dst).history().single.itemId, 1);
    final old = buildBackup(global: g, playlists: [(home, src)]);
    for (final r in (old['playlists'] as List).first['progress'] as List) {
      (r as Map).remove('hidden');
    }
    final fresh = Db.open(':memory:');
    restoreBackup(old, global: g, saved: [home], open: (_) => fresh);
    expect(ProgressRepo(fresh).continueWatching().single.itemId, 1);
    for (final d in [src, dst, g, fresh]) {
      d.raw.dispose();
    }
  });

  test('"lower quality" is offered only when a lower copy exists', () {
    MediaItem m(int id, String name) => MediaItem(kind: MediaKind.movie, id: id, name: name);
    final copies = [m(1, 'Dune 4K'), m(2, 'Dune FHD'), m(3, 'Dune SD')];
    final (a, lowerA) = fallbackCopy(copies, 1);
    expect((a?.id, lowerA), (2, true));
    final (b, lowerB) = fallbackCopy(copies, 3);
    expect(lowerB, isFalse);
    expect(b?.id, isNot(3));
  });
}
