import 'dart:math' show max;

/// Whether playback is inside a known intro. Earlier scenes are left intact.
bool isInsideIntro(int positionMs, int? startMs, int? endMs) {
  if (startMs == null || endMs == null || startMs < 0 || endMs <= startMs) return false;
  return positionMs >= startMs && positionMs < endMs - 1500;
}

/// What a chapter title means for skip-intro / skip-credits.
enum ChapterKind { intro, credits, other }

final _introChapterRe = RegExp(
  r'intro|opening|^op$|^op\b|title sequence|credits? open|مقدمة|مقدمه|تتر|شارة',
  caseSensitive: false,
);
final _creditsChapterRe = RegExp(
  r'credits?|ending|^ed$|^ed\b|outro|نهاية|النهاية|تتر النهاية',
  caseSensitive: false,
);

/// Classifies a chapter by title and position.
///
/// Credits only count near the end: the chapter must start in the second
/// half and within the last `max(600s, 25% of the runtime)`. An "Ending" /
/// "Credits" chapter in the middle (a recap, an ending-theme reprise, a
/// mislabelled scene) must not enable Skip credits or pull the up-next
/// card up mid-episode. Without a known duration the near-end test cannot
/// pass, so such a chapter is never credits.
///
/// Intro chapters keep the old rule: an intro/opening title starting
/// inside the first 15 minutes. Credits are checked first so an Arabic
/// تتر (which matches both patterns) near the end is credits, while
/// "Opening credits" at the start stays an intro.
ChapterKind classifyChapter(
  String title, {
  required double startSec,
  required double durationSec,
}) {
  final t = title.trim();
  if (t.isEmpty || startSec < 0) return ChapterKind.other;
  if (_creditsChapterRe.hasMatch(t) &&
      durationSec > 0 &&
      startSec >= durationSec * 0.5 &&
      durationSec - startSec <= max(600.0, durationSec * 0.25) &&
      startSec < durationSec) {
    return ChapterKind.credits;
  }
  if (startSec < 15 * 60 && _introChapterRe.hasMatch(t)) return ChapterKind.intro;
  return ChapterKind.other;
}
