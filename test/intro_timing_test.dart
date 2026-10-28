import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/intro_timing.dart';

void main() {
  test('a scene before a delayed intro is never skipped', () {
    expect(isInsideIntro(60000, 90000, 150000), isFalse);
    expect(isInsideIntro(90000, 90000, 150000), isTrue);
    expect(isInsideIntro(140000, 90000, 150000), isTrue);
    expect(isInsideIntro(149000, 90000, 150000), isFalse);
  });
  test('missing or invalid timing is not an intro', () {
    expect(isInsideIntro(10000, null, 90000), isFalse);
    expect(isInsideIntro(10000, 10000, 9000), isFalse);
    expect(isInsideIntro(10000, -1, 90000), isFalse);
  });
}
