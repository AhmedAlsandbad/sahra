import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/multiview_layout.dart';
import 'package:sahra/state/prefs.dart';

void main() {
  group('multiviewRects', () {
    test('grid 2 side by side, 4 in 2x2, tiles tile the area', () {
      expect(multiviewRects('grid', 2, 800, 600),
          [(0.0, 0.0, 400.0, 600.0), (400.0, 0.0, 400.0, 600.0)]);
      final r = multiviewRects('grid', 4, 800, 600);
      expect(r.length, 4);
      expect(r[3], (400.0, 300.0, 400.0, 300.0));
      final area = r.fold<double>(0, (a, e) => a + e.$3 * e.$4);
      expect(area, 800 * 600);
    });

    test('columns are tall and equal', () {
      final r = multiviewRects('columns', 3, 900, 600);
      expect(r, [(0.0, 0.0, 300.0, 600.0), (300.0, 0.0, 300.0, 600.0), (600.0, 0.0, 300.0, 600.0)]);
    });

    test('main_side hero 70% + stacked side', () {
      final r = multiviewRects('main_side', 3, 1000, 600);
      expect(r[0], (0.0, 0.0, 700.0, 600.0));
      expect(r[1].$2, 0);
      expect(r[2].$2, 300);
    });

    test('focus_strip puts focused tile on top, rest in strip', () {
      final r = multiviewRects('focus_strip', 4, 800, 600, focus: 2);
      expect(r[2], (0.0, 0.0, 800.0, 444.0));
      for (final i in [0, 1, 3]) {
        expect(r[i].$2, 444);
        expect(r[i].$4, 156);
      }
      // Moving focus moves the big rect.
      final r2 = multiviewRects('focus_strip', 4, 800, 600, focus: 0);
      expect(r2[0].$3, 800);
    });

    test('count clamps to 4 and legacy layouts normalize', () {
      expect(multiviewRects('grid', 9, 800, 600).length, 4);
      expect(normalizeMultiviewLayout('side_by_side'), 'columns');
      expect(normalizeMultiviewLayout('three_up'), 'grid');
      expect(normalizeMultiviewLayout('nope'), 'grid');
      expect(multiviewRects('side_by_side', 2, 800, 600),
          multiviewRects('columns', 2, 800, 600));
    });
  });

  group('buffer caps + connection guard', () {
    test('caps stay within total ceiling at 4 tiles', () {
      final c = multiviewBufferCaps(4);
      expect(c.demuxerMiB * 4, lessThanOrEqualTo(128));
      expect(c.backMiB * 4, lessThanOrEqualTo(32));
      expect(multiviewBufferCaps(2).demuxerMiB, 32);
    });

    test('confirm only when exceeding known limit', () {
      expect(multiviewNeedsConfirm(1, 2), isFalse);
      expect(multiviewNeedsConfirm(2, 2), isTrue);
      expect(multiviewNeedsConfirm(3, 1), isTrue);
      expect(multiviewNeedsConfirm(3, null), isFalse);
    });
  });

  group('saved sets compat', () {
    test('old save without layout and legacy layout ids load', () {
      final old = SavedMultiview.fromJson({'name': 'a', 'ids': [1, 2]});
      expect(old!.layout, 'grid');
      final legacy = SavedMultiview.fromJson(
          {'name': 'b', 'ids': [1, 2, 3], 'layout': 'side_by_side'});
      expect(legacy!.ids.length, 3);
      expect(normalizeMultiviewLayout(legacy.layout), 'columns');
    });

    test('new layouts round-trip, ids capped at 4', () {
      final m = SavedMultiview.fromJson(
          {'name': 'c', 'ids': [1, 2, 3, 4, 5], 'layout': 'focus_strip'});
      expect(m!.layout, 'focus_strip');
      expect(m.ids.length, 4);
    });
  });

  group('empty-slot fill + focus after remove', () {
    test('first empty slot is filled before growing the grid', () {
      expect(multiviewFirstEmpty([true, false, true]), 1);
      expect(multiviewFirstEmpty([false]), 0);
      expect(multiviewFirstEmpty([true, true]), isNull);
      expect(multiviewFirstEmpty(const []), isNull);
    });

    test('removing a tile before the focused one shifts focus with it', () {
      expect(multiviewFocusAfterRemove(2, 0, 3), 1);
      expect(multiviewFocusAfterRemove(3, 1, 3), 2);
      expect(multiviewFocusAfterRemove(1, 2, 3), 1, reason: 'removed after focus');
      expect(multiviewFocusAfterRemove(0, 1, 2), 0);
    });

    test('removing the focused tile clamps to the remaining tiles', () {
      expect(multiviewFocusAfterRemove(2, 2, 3), 2, reason: 'next tile slides in');
      expect(multiviewFocusAfterRemove(3, 3, 3), 2, reason: 'was last, step back');
      expect(multiviewFocusAfterRemove(0, 0, 0), 0, reason: 'fresh empty tile');
    });
  });

}
