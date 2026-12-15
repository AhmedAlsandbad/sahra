import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/backup.dart';

void main() {
  late Directory dir;
  final opened = <Db>[];
  setUp(() => dir = Directory.systemTemp.createTempSync('sahra-backup-'));
  tearDown(() {
    // Windows can't delete a database file that is still open.
    for (final d in opened) {
      d.raw.dispose();
    }
    opened.clear();
    dir.deleteSync(recursive: true);
  });

  Db fresh(String name) {
    final d = Db.open('${dir.path}/$name.db');
    opened.add(d);
    return d;
  }
  const home = AccountInfo(id: 'a', name: 'Home', server: 'http://panel.example:8080/', username: 'me');

  void addProgress(Db d, String key, int pos, int at) => d.raw.execute(
      'INSERT INTO progress(key, kind, item_id, title, position_ms, updated_at) VALUES(?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(key) DO UPDATE SET position_ms = excluded.position_ms, updated_at = excluded.updated_at',
      [key, 'movie', 7, 'Dune', pos, at]);

  test('secrets, tokens and device-only keys stay out', () {
    for (final k in ['opensubtitles_key', 'tmdb_key', 'trakt_access', 'pw:a', 'accounts', 'window_maximized', 'some_password']) {
      expect(backupKeepsKey(k), isFalse, reason: k);
    }
    for (final k in ['theme', 'locale', 'sub_scale', 'intro:12', 'home_rows', 'favorites_order']) {
      expect(backupKeepsKey(k), isTrue, reason: k);
    }
  });

  test('a backup restores favourites, progress and settings on a fresh device', () {
    final g1 = fresh('g1'), p1 = fresh('p1');
    g1.setKv('theme', 'midnight');
    g1.setKv('opensubtitles_key', 'SECRET');
    p1.setKv('sub_scale', '1.2');
    p1.setKv('trakt_access', 'TOKEN');
    p1.raw.execute('INSERT INTO favorites(kind, id, added_at) VALUES(?, ?, ?)', ['movie', 7, 1]);
    addProgress(p1, 'movie:7', 60000, 100);
    final backup = buildBackup(global: g1, playlists: [(home, p1)]);
    expect(backup.toString().contains('SECRET'), isFalse);
    expect(backup.toString().contains('TOKEN'), isFalse);

    final g2 = fresh('g2'), p2 = fresh('p2');
    const sameOnNewMac = AccountInfo(id: 'z', name: 'Home', server: 'HTTP://panel.example:8080', username: 'ME');
    final r = restoreBackup(backup, global: g2, saved: [sameOnNewMac], open: (_) => p2);
    expect(r.restored, ['Home']);
    expect(g2.getKv('theme'), 'midnight');
    expect(g2.getKv('opensubtitles_key'), isNull);
    expect(p2.getKv('sub_scale'), '1.2');
    expect(p2.raw.select('SELECT id FROM favorites').single['id'], 7);
    expect(p2.raw.select('SELECT position_ms FROM progress').single['position_ms'], 60000);
  });

  test('newer progress on this device is kept', () {
    final g = fresh('g'), src = fresh('src'), dst = fresh('dst');
    addProgress(src, 'movie:7', 1000, 100);
    addProgress(dst, 'movie:7', 9000, 200);
    restoreBackup(buildBackup(global: g, playlists: [(home, src)]), global: g, saved: [home], open: (_) => dst);
    expect(dst.raw.select('SELECT position_ms FROM progress').single['position_ms'], 9000);
  });

  test('a playlist not saved here is reported, and other files are refused', () {
    final g = fresh('g'), p = fresh('p');
    final backup = buildBackup(global: g, playlists: [(home, p)]);
    final r = restoreBackup(backup, global: g, saved: const [], open: (_) => p);
    expect(r.missing, ['Home']);
    expect(() => restoreBackup({'hello': 1}, global: g, saved: const [], open: (_) => p), throwsFormatException);
  });
}
