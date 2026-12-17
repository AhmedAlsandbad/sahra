/// Provider genre tags come in English and Arabic spellings ("Comedy",
/// "كوميديا", "كوميدي"). These groups fold them into one filter chip; the
/// key is the English name, and filtering matches any spelling.
const _groups = <String, (String, List<String>)>{
  'Drama': ('دراما', ['drama', 'دراما', 'درامي', 'درامى']),
  'Comedy': ('كوميديا', ['comedy', 'كوميدي', 'كوميديا', 'كوميدى', 'كوميدية']),
  'Action': ('أكشن', ['action', 'أكشن', 'اكشن', 'حركة']),
  'Adventure': ('مغامرات', ['adventure', 'مغامرة', 'مغامرات']),
  'Animation': ('رسوم متحركة', ['animation', 'رسوم متحركة', 'انيميشن', 'أنيميشن', 'انمي', 'أنمي', 'كرتون']),
  'Crime': ('جريمة', ['crime', 'جريمة', 'جرائم']),
  'Mystery': ('غموض', ['mystery', 'غموض']),
  'Family': ('عائلي', ['family', 'عائلي', 'عائلى', 'عائلة', 'عائلية']),
  'Kids': ('أطفال', ['kids', 'أطفال', 'اطفال', 'children']),
  'Documentary': ('وثائقي', ['documentary', 'وثائقي', 'وثائقى', 'وثائقية']),
  'Sci-Fi & Fantasy': ('خيال علمي', ['sci-fi & fantasy', 'sci-fi', 'science fiction', 'خيال علمي', 'خيال علمى']),
  'Fantasy': ('فانتازيا', ['fantasy', 'فانتازيا', 'فانتازي']),
  'Horror': ('رعب', ['horror', 'رعب']),
  'Thriller': ('إثارة', ['thriller', 'إثارة', 'اثارة', 'تشويق']),
  'Romance': ('رومانسي', ['romance', 'رومانسي', 'رومانسى', 'رومانسية', 'رومانس']),
  'History': ('تاريخي', ['history', 'تاريخي', 'تاريخى', 'تاريخ']),
  'War': ('حرب', ['war', 'war & politics', 'حرب', 'حروب']),
  'Music': ('موسيقى', ['music', 'موسيقى', 'موسيقي', 'غنائي']),
  'Reality': ('واقعي', ['reality', 'تلفزيون الواقع', 'واقعي']),
  'News': ('أخبار', ['news', 'أخبار', 'اخبار']),
  'Sport': ('رياضة', ['sport', 'sports', 'رياضة', 'رياضي']),
};

final _aliasToKey = <String, String>{
  for (final MapEntry(key: k, value: (_, aliases)) in _groups.entries)
    for (final a in aliases) a: k,
};

/// The group key for a raw provider genre, or the trimmed raw name when it
/// belongs to no group.
String genreKey(String raw) {
  final t = raw.trim();
  return _aliasToKey[t.toLowerCase()] ?? t;
}

/// Every spelling that [key] stands for (lower-case), for filtering.
List<String> genreAliases(String key) => _groups[key]?.$2 ?? [key.toLowerCase()];

/// The chip label for [key] in the app's language.
String genreLabel(String key, {required bool ar}) {
  final g = _groups[key];
  if (g == null) return key;
  return ar ? g.$1 : key;
}
