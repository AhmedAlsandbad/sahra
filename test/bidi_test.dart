import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/bidi.dart';

void main() {
  group('contentDirection (code-unit ranges, ex-regex equivalence)', () {
    test('Arabic and Hebrew are RTL', () {
      expect(contentDirection('السلام عليكم'), TextDirection.rtl);
      expect(contentDirection('שלום'), TextDirection.rtl);
      expect(contentDirection('مسلسل 2024'), TextDirection.rtl);
      // Arabic presentation forms (U+FB1D–U+FDFF / U+FE70–U+FEFF).
      expect(contentDirection('\uFDF2'), TextDirection.rtl);
      expect(contentDirection('\uFE8D'), TextDirection.rtl);
    });

    test('Latin, Greek and Cyrillic are LTR', () {
      expect(contentDirection('Breaking Bad'), TextDirection.ltr);
      expect(contentDirection('Amélie'), TextDirection.ltr);
      expect(contentDirection('Αλφα'), TextDirection.ltr);
      expect(contentDirection('Москва'), TextDirection.ltr);
    });

    test('first strong character wins', () {
      expect(contentDirection('2024 مسلسل'), TextDirection.rtl);
      expect(contentDirection('2024 Series'), TextDirection.ltr);
      expect(contentDirection('— فيلم'), TextDirection.rtl);
      expect(contentDirection('[Action] أكشن'), TextDirection.ltr);
      expect(contentDirection('أكشن Action'), TextDirection.rtl);
    });

    test('digits and symbols only have no direction', () {
      expect(contentDirection(''), isNull);
      expect(contentDirection('2024'), isNull);
      expect(contentDirection('12:30'), isNull);
      expect(contentDirection('★ 8.1'), isNull);
      expect(contentDirection('🎬 4K'), TextDirection.ltr); // K is strong
      expect(contentDirection('🎬'), isNull);
    });
  });
}
