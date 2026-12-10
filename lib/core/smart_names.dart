import 'normalize.dart';

/// "Smart names": display-only cleanup of provider channel and category
/// names, and grouping of live channels that only differ by quality.
/// Raw names are always kept for matching, EPG and search.
abstract final class SmartNames {
  /// App-wide toggle (Settings → Appearance), on by default.
  static bool enabled = true;
}

// Emoji, dingbats, geometric shapes (◉ ● ■ ▶), stars and other pictographs.
final _symbols = RegExp(
  r'[\u{1F000}-\u{1FAFF}\u{2190}-\u{21FF}\u{2300}-\u{23FF}\u{25A0}-\u{25FF}'
  r'\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}\u{200D}]',
  unicode: true,
);

// One leading provider / country tag: "AR | ", "AR: ", "[AR] ", "|AR| ",
// "AR - ", "VIP|", "4K|". Only upper-case 2–4 letter codes (plus a few known
// words) followed by a separator, so "ON E" or "BBC World" stay intact.
final _prefixTag = RegExp(
  r'^\s*(?:[\[(|]\s*)?(?:[A-Z]{2,4}|VIP|VOD|4K|FHD|HD|SD|UHD)(?:\s*[\])|]\s*[-:|]?|\s*[-:|]\s*)\s*',
);

// Quality / codec tokens anywhere, optionally wrapped: "[4K]", "|SD|",
// "(FHD)", " HD", "HEVC", "H.265", "1080p", "50FPS".
final _quality = RegExp(
  r'[\[(|]?\s*\b(?:4K|UHD|FHD|HD|SD|HQ|LQ|HEVC|H\.?26[45]|X26[45]|1080[PI]?|720[PI]?|576[PI]?|480[PI]?|360[PI]?|2160[PI]?|[2-6]0\s?FPS)\b\s*[\])|]?',
  caseSensitive: false,
);

final _emptyBrackets = RegExp(r'[\[(]\s*[\])]|\|\s*\|');
final _edges = RegExp(r'^[\s|:\-–•·.,_/]+|[\s|:\-–•·.,_/]+$');
final _spaces = RegExp(r'\s+');

String _strip(String input, {required bool prefixes}) {
  var s = input.replaceAll(_symbols, ' ');
  if (prefixes) {
    // Providers sometimes stack tags: "VIP | AR | MBC".
    for (var i = 0; i < 3; i++) {
      final next = s.replaceFirst(_prefixTag, '');
      if (next == s) break;
      s = next;
    }
  }
  s = s.replaceAll(_quality, ' ').replaceAll(_emptyBrackets, ' ');
  s = s.replaceAll(_spaces, ' ').replaceAll(_edges, '').trim();
  return s;
}

/// "AR | MBC مصر HD ◉" → "MBC مصر". Falls back to the raw name if
/// cleaning would leave nothing.
String cleanChannelName(String raw) {
  final s = _strip(raw, prefixes: true);
  return s.isEmpty ? raw.trim() : s;
}

/// "VOD | AR | ACTION ⭐ [4K]" → "ACTION".
String cleanCategoryName(String raw) {
  final s = _strip(cleanCategory(raw), prefixes: true);
  return s.isEmpty ? raw.trim() : s;
}

/// Key shared by channels that are the same channel in different qualities.
String channelGroupKey(String raw) => normalizeForSearch(_strip(raw, prefixes: true));

/// Picks the next variant to try after [current] failed: the best-quality
/// one that hasn't been tried yet, or null when all were tried.
T? nextUntried<T>(List<T> variants, Set<T> tried) {
  for (final v in variants) {
    if (!tried.contains(v)) return v;
  }
  return null;
}
