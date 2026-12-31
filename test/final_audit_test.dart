import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/backup.dart';
import 'package:sahra/data/catalog_repo.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/data/xmltv.dart';

void main() {
  test('a gzip feed whose first chunk is one byte is still unzipped', () async {
    final z = gzip.encode(utf8.encode('<tv></tv>'));
    final chunks = Stream<List<int>>.fromIterable([z.sublist(0, 1), z.sublist(1)]);
    expect(await decodeXmltvBytes(chunks).join(), '<tv></tv>');
  });

  test('a feed name shared by two countries fills neither unless it says which', () {
    final m = XmltvMatcher([
      (id: 1, name: 'UK | MBC 1', epgId: null),
      (id: 2, name: 'AR | MBC 1 HD', epgId: null),
      (id: 3, name: 'AR | MBC 1 SD', epgId: null),
    ]);
    expect(m.match('mbc1', ['MBC 1']), isEmpty);
    expect(m.match('x', ['AR | MBC 1'])..sort(), [2, 3]);
  });

  test('history search ignores hamza and diacritics, and pages keep a stable order', () {
    final d = Db.open(':memory:');
    final p = ProgressRepo(d);
    p.save(const ProgressEntry(key: 'movie:1', kind: 'movie', itemId: 1, title: 'أحلام', positionMs: 600000, durationMs: 6000000, updatedAt: 5));
    for (var i = 2; i < 6; i++) {
      p.save(ProgressEntry(key: 'movie:$i', kind: 'movie', itemId: i, title: 'M$i', positionMs: 600000, durationMs: 6000000, updatedAt: 5));
    }
    expect(p.history(query: 'احلام').single.itemId, 1);
    final a = p.history(limit: 2), b = p.history(limit: 2, offset: 2), c = p.history(limit: 2, offset: 4);
    expect({...a, ...b, ...c}.map((e) => e.key).toSet().length, 5);
    d.raw.dispose();
  });

  test('a restore at the same watch time keeps a hide from either side', () {
    final src = Db.open(':memory:'), dst = Db.open(':memory:'), g = Db.open(':memory:');
    const home = AccountInfo(id: 'a', name: 'Home', server: 'http://x', username: 'u');
    const e = ProgressEntry(key: 'movie:1', kind: 'movie', itemId: 1, title: 'M', positionMs: 600000, durationMs: 6000000, updatedAt: 9);
    ProgressRepo(src).save(e);
    ProgressRepo(src).hide('movie:1');
    ProgressRepo(dst).save(e);
    restoreBackup(buildBackup(global: g, playlists: [(home, src)]), global: g, saved: [home], open: (_) => dst);
    expect(ProgressRepo(dst).continueWatching(), isEmpty);
    for (final d in [src, dst, g]) {
      d.raw.dispose();
    }
  });

  test('loading a whole 50,000-channel folder stays fast', () {
    final d = Db.open(':memory:');
    d.raw.execute('BEGIN');
    final st = d.raw.prepare("INSERT INTO items(kind, id, name, num, category_id, norm) VALUES('live', ?, ?, ?, ?, ?)");
    for (var i = 1; i <= 50000; i++) {
      st.execute([i, 'Channel $i', i, i <= 25000 ? '1' : '2', 'channel $i']);
    }
    st.dispose();
    d.raw.execute('COMMIT');
    final sw = Stopwatch()..start();
    final all = CatalogRepo(d).liveAll();
    final ms = sw.elapsedMilliseconds;
    expect(all.length, 50000);
    expect(all[100].channelNum, 101); // channel 100 → 101 is in the list
    // ignore: avoid_print
    print('liveAll(50000): ${ms}ms');
    expect(ms, lessThan(2000));
    d.raw.dispose();
  });
}
