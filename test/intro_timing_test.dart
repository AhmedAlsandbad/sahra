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

  group('classifyChapter', () {
    ChapterKind kind(String title, double start, double dur) =>
        classifyChapter(title, startSec: start, durationSec: dur);

    test('credits chapter near the end of a 45-minute episode', () {
      // dur 2700: second half from 1350, last max(600, 675)=675s from 2025.
      expect(kind('Ending', 2100, 2700), ChapterKind.credits);
      expect(kind('Credits', 2025, 2700), ChapterKind.credits, reason: 'boundary inclusive');
      expect(kind('تتر النهاية', 2550, 2700), ChapterKind.credits);
      expect(kind('ED', 2600, 2700), ChapterKind.credits);
    });

    test('mid-episode ending/credits chapters are not credits', () {
      expect(kind('Ending', 1800, 2700), ChapterKind.other,
          reason: 'second half but 900s remain, over the 675s window');
      expect(kind('Ending', 2024, 2700), ChapterKind.other);
      expect(kind('Credits', 90, 2700), ChapterKind.other,
          reason: 'opening credits named just "Credits"');
      expect(kind('Ending', 4000, 7200), ChapterKind.other,
          reason: 'past halfway but 3200s remain, over max(600, 1800)');
      expect(kind('Credits', 2000, 0), ChapterKind.other,
          reason: 'unknown duration cannot prove near-end');
    });

    test('short and long runtimes use max(600, 25%)', () {
      // 20 min: window is 600s, so from 600 (also the halfway point).
      expect(kind('Credits', 600, 1200), ChapterKind.credits);
      expect(kind('Credits', 599, 1200), ChapterKind.other);
      // 2 h: window is 1800s, so from 5400.
      expect(kind('Outro', 5400, 7200), ChapterKind.credits);
      expect(kind('Outro', 5399, 7200), ChapterKind.other);
    });

    test('intro chapters stay in the first 15 minutes', () {
      expect(kind('Opening credits', 30, 2700), ChapterKind.intro);
      expect(kind('Intro', 60, 2700), ChapterKind.intro);
      expect(kind('OP', 0, 2700), ChapterKind.intro);
      expect(kind('تتر', 20, 2700), ChapterKind.intro);
      expect(kind('Intro', 1000, 2700), ChapterKind.other,
          reason: 'an "intro" past 15 minutes is a scene, not the opening');
      expect(kind('Part 2', 2100, 2700), ChapterKind.other);
      expect(kind('', 2100, 2700), ChapterKind.other);
    });
  });
}
