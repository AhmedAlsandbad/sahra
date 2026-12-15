import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/state/app_state.dart';

void main() {
  MediaItem movie(int id, String name, {String? year}) =>
      MediaItem(kind: MediaKind.movie, id: id, name: name, year: year);

  const other = AccountInfo(id: 'b', name: 'Second', server: 'http://example.test', username: 'u');
  const third = AccountInfo(id: 'c', name: 'Third', server: 'http://example.test', username: 'u');

  test('titles the active playlist already has are left out', () {
    final local = [movie(1, 'Inception', year: '2010')];
    final out = onlyElsewhere(local, [
      PeerResult(other, movie(50, 'Inception', year: '2010')),
      PeerResult(other, movie(51, 'Dune', year: '2021')),
    ]);
    expect(out.map((r) => r.item.id), [51]);
  });

  test('a title in two other playlists shows once, from the first', () {
    final out = onlyElsewhere(const [], [
      PeerResult(other, movie(7, 'Dune', year: '2021')),
      PeerResult(third, movie(9, 'Dune', year: '2021')),
    ]);
    expect(out, hasLength(1));
    expect(out.single.account.id, 'b');
  });

  test('a movie and a series with the same name are both kept', () {
    final out = onlyElsewhere(const [], [
      PeerResult(other, movie(7, 'Fargo', year: '1996')),
      PeerResult(other, MediaItem(kind: MediaKind.series, id: 7, name: 'Fargo', year: '1996')),
    ]);
    expect(out, hasLength(2));
  });

  test('the reader connection never writes', () {
    final dir = Directory.systemTemp.createTempSync('sahra_peer');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/p.db';
    Db.open(path).raw.dispose();
    final r = Db.openReader(path);
    addTearDown(r.raw.dispose);
    expect(r.raw.select('SELECT count(*) AS n FROM items').first['n'], 0);
    expect(() => r.raw.execute("INSERT INTO kv(k, v) VALUES('x', 'y')"), throwsA(anything));
  });
}
