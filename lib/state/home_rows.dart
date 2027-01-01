import '../core/strings.dart';
import '../data/models.dart';
import 'app_state.dart';

/// Home rows the user can show / hide / reorder.
class HomeRows {
  static const builtIns = ['continue', 'peer_continue', 'live_now', 'recent_channels', 'trakt_watchlist', 'watching', 'because', 'multiviews', 'mylist', 'top10', 'new_series', 'new_movies', 'peer_new', 'top_rated', 'mood', 'upcoming'];

  /// Rows added after people had already customised their home. They are
  /// slotted in once (each hides itself while it has nothing to show), and
  /// stay removed if the user takes them out again.
  static const lateAdditions = ['because', 'multiviews', 'peer_continue', 'peer_new', 'mood', 'upcoming'];

  static List<String> defaults(AppState app) {
    final hidden = app.prefs.hiddenSections;
    final out = ['continue', 'peer_continue', 'live_now', 'watching', 'upcoming', 'because', 'mood', 'multiviews', 'mylist', 'trakt_watchlist', 'top10', 'new_series', 'new_movies', 'peer_new'];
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

  static List<String> current(AppState app) {
    final saved = app.prefs.homeRows;
    if (saved == null) return defaults(app);
    final (rows, changed) = withLateAdditions(saved, app.prefs.knownHomeRows);
    if (changed) {
      app.prefs.homeRows = rows;
      app.prefs.knownHomeRows = builtIns;
    }
    return rows;
  }

  /// Adds rows from [lateAdditions] that this user has never been offered
  /// ([known] is null for homes customised before the list existed), right
  /// after "watching" / "continue". Returns the rows and whether they changed.
  static (List<String>, bool) withLateAdditions(List<String> saved, List<String>? known) {
    final seen = known ?? [for (final b in builtIns) if (!lateAdditions.contains(b)) b];
    final fresh = [for (final b in lateAdditions) if (!seen.contains(b) && !saved.contains(b)) b];
    if (fresh.isEmpty) return (saved, known == null);
    final out = [...saved];
    var at = out.indexOf('watching');
    if (at < 0) at = out.indexOf('continue');
    out.insertAll(at < 0 ? 0 : at + 1, fresh);
    return (out, true);
  }

  static void save(AppState app, List<String> rows) {
    app.prefs.homeRows = rows;
    app.prefs.knownHomeRows = builtIns;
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
      case 'because':
        return s.ar ? 'مقترح لك' : 'Picked for you';
      case 'multiviews':
        return s.ar ? 'مشاهدة متعددة محفوظة' : 'Saved multiviews';
      case 'upcoming':
        return s.ar ? 'الحلقات الجاية' : 'Coming up';
      case 'mood':
        return s.ar ? 'مزاجك إيه النهارده؟' : "What's your mood?";
      case 'top_rated':
        return s.topRated;
      case 'peer_continue':
        return s.ar ? 'كمّل من بلايليستاتك التانية' : 'Continue from your other playlists';
      case 'peer_new':
        return s.ar ? 'جديد في بلايليستاتك التانية' : 'New in your other playlists';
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
