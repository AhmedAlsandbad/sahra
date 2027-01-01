import 'dart:isolate';

import '../data/catalog_repo.dart';
import '../data/models.dart';
import 'db.dart';
import 'genres.dart';

/// "What's your mood?" on Home. Each mood stands for genre groups from
/// genres.dart; a title matches when its provider genre, or its category's
/// name, is one of those genres in any spelling. Nothing is guessed: a mood
/// with too few real matches in this library isn't offered.
class Mood {
  final String id;
  final String en;
  final String ar;
  final List<String> genres;
  const Mood(this.id, this.en, this.ar, this.genres);

  String label(bool isAr) => isAr ? ar : en;

  /// Spellings to look for. Short English words ("war") are left out of
  /// category matching, where they'd hit inside other words.
  List<String> get spellings => {for (final g in genres) ...genreAliases(g)}.toList();
}

const moods = <Mood>[
  Mood('laugh', 'Something funny', 'عايز أضحك', ['Comedy']),
  Mood('thrill', 'Action and thrills', 'أكشن وإثارة', ['Action', 'Thriller', 'Adventure']),
  Mood('family', 'With the family', 'مع العيلة', ['Family', 'Kids', 'Animation']),
  Mood('romance', 'Something romantic', 'حاجة رومانسي', ['Romance']),
  Mood('mystery', 'Crime and mystery', 'جريمة وغموض', ['Crime', 'Mystery']),
  Mood('scary', 'Something scary', 'عايز أتخض', ['Horror']),
  Mood('scifi', 'Sci-fi and fantasy', 'خيال علمي وفانتازيا', ['Sci-Fi & Fantasy', 'Fantasy']),
  Mood('real', 'True stories', 'قصص حقيقية', ['Documentary', 'History']),
];

/// A mood is offered only with at least this many matching titles.
const moodMinTitles = 8;

/// Each mood's best titles, read on a background isolate (about a third of
/// a second on a 30,000-title library, too long for the UI thread).
Future<Map<String, List<MediaItem>>> moodPicksInBackground(String dbPath) => Isolate.run(() {
      final d = Db.openReader(dbPath);
      try {
        final repo = CatalogRepo(d);
        return {for (final m in moods) m.id: repo.byGenreSpellings(m.spellings, limit: 60)};
      } finally {
        d.raw.dispose();
      }
    });
