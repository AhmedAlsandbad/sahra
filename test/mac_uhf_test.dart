import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/core/theme.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/state/home_rows.dart';
import 'package:sahra/state/prefs.dart';

void main() {
  group('home rows added after the home was customised', () {
    test('are slotted in once, after "watching"', () {
      final (rows, changed) = HomeRows.withLateAdditions(['continue', 'watching', 'mylist'], null);
      expect(changed, isTrue);
      expect(rows, ['continue', 'watching', 'because', 'multiviews', 'peer_continue', 'peer_new', 'mood', 'upcoming', 'mylist']);
    });

    test('go after "continue" when there is no "watching" row', () {
      final (rows, _) = HomeRows.withLateAdditions(['continue', 'mylist'], null);
      expect(rows, ['continue', 'because', 'multiviews', 'peer_continue', 'peer_new', 'mood', 'upcoming', 'mylist']);
    });

    test('stay out once the user has seen and removed them', () {
      final (rows, changed) = HomeRows.withLateAdditions(['continue', 'mylist'], HomeRows.builtIns);
      expect(changed, isFalse);
      expect(rows, ['continue', 'mylist']);
    });

    test('are not added twice', () {
      final (rows, _) = HomeRows.withLateAdditions(['because', 'continue'], null);
      expect(rows.where((r) => r == 'because').length, 1);
      expect(rows, contains('multiviews'));
    });
  });

  group('saved multiviews', () {
    test('save, replace the same channels, remove, and cap the list', () {
      final prefs = Prefs(Db.open(':memory:'));
      expect(prefs.savedMultiviews, isEmpty);

      prefs.saveMultiview('Football', [1, 2, 3]);
      prefs.saveMultiview('News', [4, 5]);
      expect(prefs.savedMultiviews.map((m) => m.name), ['News', 'Football']);

      // Same channels in the same order replace the old entry (renamed).
      prefs.saveMultiview('Matches', [1, 2, 3]);
      expect(prefs.savedMultiviews.map((m) => m.name), ['Matches', 'News']);
      expect(prefs.savedMultiviews.first.ids, [1, 2, 3]);

      prefs.removeMultiview('4,5');
      expect(prefs.savedMultiviews.map((m) => m.name), ['Matches']);

      for (var i = 0; i < 12; i++) {
        prefs.saveMultiview('', [100 + i]);
      }
      expect(prefs.savedMultiviews.length, Prefs.maxSavedMultiviews);
      // An empty name falls back to the channel ids.
      expect(prefs.savedMultiviews.first.name, '111');
    });

    test('layout round-trips and old saves default to grid', () {
      final prefs = Prefs(Db.open(':memory:'));
      prefs.saveMultiview('Match', [1, 2, 3, 4], layout: 'main_side');
      expect(prefs.savedMultiviews.first.layout, 'main_side');
      // Re-saving the same channels updates the arrangement in place.
      prefs.saveMultiview('Match', [1, 2, 3, 4], layout: 'three_up');
      expect(prefs.savedMultiviews, hasLength(1));
      expect(prefs.savedMultiviews.first.layout, 'three_up');
      // A save from before layouts existed (no 'layout' key) loads as grid,
      // and an unknown layout name falls back to grid too.
      prefs.db.setKv('saved_multiviews',
          '[{"name":"Old","ids":[7,8]},{"name":"Odd","ids":[9],"layout":"spiral"}]');
      expect(prefs.savedMultiviews.map((m) => m.layout), ['grid', 'grid']);
    });

    test('ignores bad stored data', () {
      expect(SavedMultiview.fromJson({'name': 'x', 'ids': []}), isNull);
      expect(SavedMultiview.fromJson({'name': 'x', 'ids': ['7', 8, 'bad']})!.ids, [7, 8]);
      expect(SavedMultiview.fromJson({'ids': [1, 2, 3, 4, 5]})!.ids, [1, 2, 3, 4]);
    });
  });

  test('"Picked for you" is seeded by the title played last', () {
    final progress = ProgressRepo(Db.open(':memory:'));
    expect(progress.lastTitle(), isNull);

    progress.save(const ProgressEntry(
        key: 'm:10', kind: 'movie', itemId: 10, title: 'Film', positionMs: 600000, durationMs: 6000000, updatedAt: 1));
    expect(progress.lastTitle(), (MediaKind.movie, 10));

    progress.save(const ProgressEntry(
        key: 'e:55', kind: 'episode', itemId: 55, seriesId: 7, season: 1, episode: 2, title: 'Show',
        positionMs: 900000, durationMs: 2400000, updatedAt: 2));
    expect(progress.lastTitle(), (MediaKind.series, 7));

    // A few seconds of a newer title don't count as having watched it.
    progress.save(const ProgressEntry(
        key: 'm:11', kind: 'movie', itemId: 11, title: 'Trailer-ish', positionMs: 5000, durationMs: 6000000, updatedAt: 3));
    expect(progress.lastTitle(), (MediaKind.series, 7));
  });

  test('Mac Graphite palette is offered', () {
    final p = Palette.byId('graphite');
    expect(p.id, 'graphite');
    expect(Palette.all, contains(p));
  });
}
