import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/state/app_state.dart';
import 'package:sahra/ui/screens/player.dart' show isNetworkPlaybackError;

void main() {
  MediaItem item(MediaKind kind, int id, String name, {String? year}) =>
      MediaItem(kind: kind, id: id, name: name, year: year);

  group('sameTitle', () {
    test('a movie matches by title and year', () {
      final hits = [
        item(MediaKind.movie, 1, 'Dune', year: '1984'),
        item(MediaKind.movie, 2, 'EN | Dune 4K', year: '2021'),
      ];
      expect(sameTitle(hits, kind: MediaKind.movie, title: 'Dune', year: '2021')?.id, 2);
    });

    test('a missing year on one side still matches the title', () {
      final hits = [item(MediaKind.movie, 3, 'Inception')];
      expect(sameTitle(hits, kind: MediaKind.movie, title: 'Inception', year: '2010')?.id, 3);
    });

    test('a different year is not the same movie', () {
      final hits = [item(MediaKind.movie, 4, 'Dune', year: '1984')];
      expect(sameTitle(hits, kind: MediaKind.movie, title: 'Dune', year: '2021'), isNull);
    });

    test('a series never matches a movie of the same name', () {
      final hits = [item(MediaKind.movie, 5, 'Fargo', year: '1996')];
      expect(sameTitle(hits, kind: MediaKind.series, title: 'Fargo', year: '1996'), isNull);
    });

    test('a channel matches by name with quality tags ignored', () {
      final hits = [
        item(MediaKind.live, 10, 'MBC 2 HD'),
        item(MediaKind.live, 11, 'MBC 1 FHD'),
      ];
      expect(sameTitle(hits, kind: MediaKind.live, title: 'MBC 1 HD')?.id, 11);
    });
  });

  group('isNetworkPlaybackError', () {
    test('a refused or missing file is not a network drop', () {
      expect(isNetworkPlaybackError('HTTP error 404 Not Found'), isFalse);
      expect(isNetworkPlaybackError('Server returned 403 Forbidden (access denied)'), isFalse);
    });

    test('a timeout or reset is a network drop', () {
      expect(isNetworkPlaybackError('Connection timed out'), isTrue);
      expect(isNetworkPlaybackError('Connection reset by peer'), isTrue);
    });
  });
}
