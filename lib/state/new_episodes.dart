import '../core/db.dart';

/// Series the user follows: in My List, or with an episode watched or
/// started. Maps series id to the provider's `last_modified` stamp.
Map<int, int> followedSeriesStamps(Db db) {
  final rows = db.raw.select(
    "SELECT id, added FROM items WHERE kind = 'series' AND ("
    "id IN (SELECT id FROM favorites WHERE kind = 'series') OR "
    "id IN (SELECT series_id FROM progress WHERE series_id IS NOT NULL))",
  );
  return {for (final r in rows) r['id'] as int: (r['added'] as int?) ?? 0};
}

/// Followed series whose stamp moved forward during a refresh, which on
/// Xtream panels means episodes were added. A series with no earlier stamp
/// (0, or just added to the list) never counts, so a first sync is quiet.
List<int> seriesWithNewEpisodes(Map<int, int> before, Map<int, int> after) => [
      for (final e in after.entries)
        if ((before[e.key] ?? 0) > 0 && e.value > before[e.key]!) e.key,
    ];

/// The alert text: one title, two, or the first two and a count.
String newEpisodesBody(List<String> titles, {required bool ar}) {
  if (titles.isEmpty) return '';
  if (titles.length == 1) return titles.first;
  if (titles.length == 2) return ar ? '${titles[0]} و${titles[1]}' : '${titles[0]} and ${titles[1]}';
  final more = titles.length - 2;
  return ar ? '${titles[0]}، ${titles[1]} و$more كمان' : '${titles[0]}, ${titles[1]} and $more more';
}
