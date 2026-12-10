import '../core/strings.dart';
import '../data/models.dart';
import 'app_state.dart';

/// Home rows the user can show / hide / reorder.
class HomeRows {
  static const builtIns = ['continue', 'live_now', 'recent_channels', 'trakt_watchlist', 'watching', 'mylist', 'top10', 'new_series', 'new_movies', 'top_rated'];

  static List<String> defaults(AppState app) {
    final hidden = app.prefs.hiddenSections;
    final out = ['continue', 'live_now', 'watching', 'mylist', 'trakt_watchlist', 'top10', 'new_series', 'new_movies'];
    for (final kind in [MediaKind.series, MediaKind.movie]) {
      var n = 0;
      for (final c in app.catalog.categories(kind)) {
        if (n >= 2) break;
        if (hidden.contains('${kind.key}:${c.id}')) continue;
        out.add('cat:${kind.key}:${c.id}');
        n++;
      }
    }
    return out;
  }

  static List<String> current(AppState app) => app.prefs.homeRows ?? defaults(app);

  static void save(AppState app, List<String> rows) {
    app.prefs.homeRows = rows;
    app.layoutTick.value++;
  }

  static String label(AppState app, S s, String id) {
    switch (id) {
      case 'continue':
        return s.continueWatching;
      case 'watching':
        return s.watchingNow;
      case 'mylist':
        return s.favorites;
      case 'top10':
        return s.top10;
      case 'new_series':
        return s.recentSeries;
      case 'new_movies':
        return s.recentMovies;
      case 'recent_channels':
        return s.ar ? 'قنوات شاهدتها مؤخراً' : 'Recently watched channels';
      case 'trakt_watchlist':
        return s.ar ? 'قائمة المشاهدة على Trakt' : 'Trakt watchlist';
      case 'live_now':
        return s.ar ? 'مباشر الآن' : 'Live now';
      case 'top_rated':
        return s.topRated;
    }
    final c = parseCat(id);
    if (c == null) return id;
    final cat = app.catalog.categories(c.$1).where((x) => x.id == c.$2);
    final kindLabel = c.$1 == MediaKind.series ? s.series : s.movies;
    return cat.isEmpty ? id : '${cat.first.title} · $kindLabel';
  }

  static (MediaKind, String)? parseCat(String id) {
    if (!id.startsWith('cat:')) return null;
    final parts = id.split(':');
    if (parts.length < 3) return null;
    return (MediaKindX.parse(parts[1]), parts.sublist(2).join(':'));
  }
}
