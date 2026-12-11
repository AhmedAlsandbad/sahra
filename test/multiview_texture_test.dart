import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/multiview_texture.dart';

void main() {
  group('multiviewTextureBucket', () {
    test('single tile is uncapped in every layout', () {
      for (final layout in ['grid', 'main_side', 'side_by_side', 'three_up']) {
        expect(multiviewTextureBucket(layout, 1, 0), isNull, reason: layout);
      }
    });

    test('main_side hero is larger than side tiles', () {
      expect(multiviewTextureBucket('main_side', 4, 0), (1280, 720));
      for (var i = 1; i < 4; i++) {
        expect(multiviewTextureBucket('main_side', 4, i), (640, 360));
      }
      expect(multiviewTextureBucket('main_side', 2, 0), (1280, 720));
      expect(multiviewTextureBucket('main_side', 2, 1), (640, 360));
    });

    test('two tiles get half-window buckets, 3-4 get quarter buckets', () {
      for (final layout in ['grid', 'side_by_side', 'three_up']) {
        expect(multiviewTextureBucket(layout, 2, 0), (960, 540), reason: layout);
        expect(multiviewTextureBucket(layout, 2, 1), (960, 540), reason: layout);
        for (var i = 0; i < 4; i++) {
          expect(multiviewTextureBucket(layout, 4, i), (854, 480), reason: '$layout/$i');
        }
        expect(multiviewTextureBucket(layout, 3, 2), (854, 480), reason: layout);
      }
    });

    test('unknown layout falls back to the generic buckets', () {
      expect(multiviewTextureBucket('nope', 4, 0), (854, 480));
    });
  });
}
