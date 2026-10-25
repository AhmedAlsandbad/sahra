/// Search normalisation shared by the indexer and the query side.
/// Folds Arabic letter variants and strips diacritics so that
/// "أحمد" / "احمد" / "اَحمد" all match, and lower-cases Latin text.
final _diacritics = RegExp('[ؐ-ًؚ-ٰٟۖ-ۭـ]');
final _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _spaces = RegExp(r'\s+');

String normalizeForSearch(String input) {
  var s = input.toLowerCase();
  s = s.replaceAll(_diacritics, '');
  s = s
      .replaceAll(RegExp('[أإآٱ]'), 'ا')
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

final _prefix = RegExp(r'^\s*(\|?[A-Za-z]{2,4}\|?\s*[-|:]\s*|\|[^|]{1,6}\|\s*)');
final _brackets = RegExp(r'[\[\(\{][^\]\)\}]*[\]\)\}]');
final _year = RegExp(r'\b(19|20)\d{2}\b');

/// Cleans provider noise ("AR | Title (2023) [4K]") for metadata lookups.
String cleanTitle(String input) {
  var s = input.replaceFirst(_prefix, '');
  s = s.replaceAll(_brackets, ' ');
  s = s.replaceAll(_year, ' ');
  s = s.replaceAll(RegExp(r'\s*[-|:]\s*$'), '');
  return s.replaceAll(_spaces, ' ').trim();
}

String? extractYear(String? input) {
  if (input == null) return null;
  final m = _year.allMatches(input).toList();
  return m.isEmpty ? null : m.last.group(0);
}
