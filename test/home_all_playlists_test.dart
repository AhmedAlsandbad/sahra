import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/state/app_state.dart';
import 'package:sahra/state/home_rows.dart';

MediaItem _m(MediaKind kind, int id, String name, {String? year}) =>
    MediaItem(kind: kind, id: id, name: name, year: year);

void main() {
  group('rows from other playlists', () {
    test('dedupePeers keeps the first copy of a title', () {
      final rows = [
        _m(MediaKind.series, 1, 'The Bear', year: '2022'),
        _m(MediaKind.series, 9, 'The Bear', year: '2022'),
        _m(MediaKind.movie, 2, 'The Bear', year: '2022'),
        _m(MediaKind.series, 3, 'Dune', year: '2021'),
      ];
      final out = dedupePeers(rows, (m) => m);
      expect(out.map((m) => m.id), [1, 2, 3]);
    });

    test('a home customised earlier gets both rows once', () {
      final (rows, changed) = HomeRows.withLateAdditions(
          ['continue', 'because', 'multiviews', 'mylist'],
          ['continue', 'because', 'multiviews', 'mylist', 'top10']);
      expect(changed, isTrue);
      expect(rows.where((r) => r == 'peer_continue').length, 1);
      expect(rows.where((r) => r == 'peer_new').length, 1);
      final (again, changedAgain) = HomeRows.withLateAdditions(rows, HomeRows.builtIns);
      expect(changedAgain, isFalse);
      expect(again, rows);
    });

    test('new users see them in the default home', () {
      expect(HomeRows.builtIns, containsAll(['peer_continue', 'peer_new']));
    });
  });
}
