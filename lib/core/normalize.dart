/// Search normalisation shared by the indexer and the query side.
/// Folds Arabic letter variants and strips diacritics so that
/// "أحمد" / "احمد" / "اَحمد" all match, and lower-cases Latin text.
final _diacritics = RegExp('[ؐ-ًؚ-ٰٟۖ-ۭـ]');
final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _spaces = RegExp(r'\s+');
final _alefVariants = RegExp('[أإآٱ]');

String normalizeForSearch(String input) {
  var s = input.toLowerCase();
  s = s.replaceAll(_diacritics, '');
  s = s
      .replaceAll(_alefVariants, 'ا')
      .replaceAll('ة', 'ه')
      .replaceAll('ى', 'ي')
      .replaceAll('ؤ', 'و')
      .replaceAll('ئ', 'ي');
  s = s.replaceAll(_nonWord, ' ');
  return s.replaceAll(_spaces, ' ').trim();
}

/// Builds an FTS5 MATCH expression: every token must match as a prefix.
String? ftsQuery(String input) {
  final tokens = normalizeForSearch(input)
      .split(' ')
      .where((t) => t.isNotEmpty)
      .map((t) => '"${t.replaceAll('"', '')}"*')
      .toList();
  if (tokens.isEmpty) return null;
  return tokens.join(' ');
}

// Only upper-case country/quality codes ("AR | ", "EN - ", "4K: ") so real titles
// like "Thor: Ragnarok" are left intact.
final _prefix = RegExp(r'^\s*(\|?[A-Z0-9]{2,3}\|?\s*[-|:]\s+|\|[^|]{1,6}\|\s*)+');
final _brackets = RegExp(r'[\[\(\{][^\]\)\}]*[\]\)\}]');
final _year = RegExp(r'\b(19|20)\d{2}\b');
final _trailingSep = RegExp(r'\s*[-|:]\s*$');

/// Cleans provider noise ("AR | Title (2023) [4K]") for metadata lookups.
String cleanTitle(String input) {
  var s = input.replaceFirst(_prefix, '');
  s = s.replaceAll(_brackets, ' ');
  s = s.replaceAll(_year, ' ');
  s = s.replaceAll(_trailingSep, '');
  return s.replaceAll(_spaces, ' ').trim();
}

String? extractYear(String? input) {
  if (input == null) return null;
  final m = _year.allMatches(input).toList();
  return m.isEmpty ? null : m.last.group(0);
}

// ---------- display helpers ----------

final _catNoise = RegExp(
    r'^\s*(?:[\|\[\(]?\s*(?:[A-Z]{2,3}|VOD|VIP|SERIES|MOVIES?|FILMS?|TV|4K|FHD|HD|SD)\s*[\|\]\)\:\-–•]+\s*)+',
    caseSensitive: false);
final _qualityTag = RegExp(r'\b(4K|UHD|FHD|HD|SD|HEVC|H265|1080P?|720P?|MULTI|VIP)\b', caseSensitive: false);
final _sepEdge = RegExp(r'^[\s\|\-–:•]+|[\s\|\-–:•]+$');
final _catBrackets = RegExp(r'[\[\]\{\}【】«»]');

/// "VOD | AR | ACTION ⭐" -> "ACTION ⭐"
String cleanCategory(String input) {
  var s = input.replaceAll(_catBrackets, ' ');
  s = s.replaceFirst(_catNoise, '');
  s = s.replaceAll(_sepEdge, '').replaceAll(_spaces, ' ').trim();
  return s.isEmpty ? input.trim() : s;
}

/// Human title for cards: strips provider prefixes, years, quality tags.
String displayTitle(String input) {
  var s = cleanTitle(input);
  s = s.replaceAll(_qualityTag, ' ').replaceAll(_sepEdge, '').replaceAll(_spaces, ' ').trim();
  return s.isEmpty ? input.trim() : s;
}

/// Key used to collapse duplicate copies of the same title.
String dedupeKeyOf(String name, String? year) =>
    '${normalizeForSearch(displayTitle(name))}|${year ?? ''}';

final _seTag = RegExp(r'S\d{1,2}\s*E\d{1,3}', caseSensitive: false);
final _genericEpisode = RegExp(r'^(episode|ep)\s*\d+$', caseSensitive: false);

/// Episode titles are often "Show Name - S01E03"; fall back to a clean label.
String episodeTitle(String raw, int number, bool ar) {
  final t = raw.trim();
  if (t.isEmpty || _seTag.hasMatch(t) || _genericEpisode.hasMatch(t)) {
    return ar ? 'الحلقة $number' : 'Episode $number';
  }
  return t;
}
