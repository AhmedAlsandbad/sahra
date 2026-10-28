import '../core/normalize.dart';
import 'catalog_repo.dart';
import 'epg_repo.dart';
import 'models.dart';

/// A team we follow. Matching is done on normalised EPG titles.
class TeamDef {
  final String id;
  final String nameAr;
  final String nameEn;
  final List<String> include;
  final List<String> exclude;
  const TeamDef(this.id, this.nameAr, this.nameEn, this.include, this.exclude);

  bool matches(String norm) {
    if (!include.any((t) => norm.contains(normalizeForSearch(t)))) return false;
    return !exclude.any((t) => norm.contains(normalizeForSearch(t)));
  }
}

const kTeams = [
  TeamDef('ahly', 'الأهلي', 'Al Ahly', ['الأهلي', 'al ahly', 'ahly sc'], [
    // Other clubs called "Al-Ahli"
    'الأهلي السعودي', 'أهلي جدة', 'أهلي جده', 'al ahly saudi', 'al ahly jeddah',
    'al ahli jeddah', 'شباب الأهلي', 'shabab al ahli', 'الأهلي القطري', 'الأهلي بنغازي',
    'الأهلي طرابلس', 'الأهلي البحريني', 'الأهلي الأردني', 'الأهلي صنعاء',
    'الأهلي الخرطوم', 'أهلي ود مدني', 'البنك الأهلي',
  ]),
  TeamDef('madrid', 'ريال مدريد', 'Real Madrid', ['ريال مدريد', 'real madrid'],
      ['كاستيا', 'castilla', 'سيدات', 'femenino', 'women', 'باسكت', 'basket', 'سلة']),
  TeamDef('egypt', 'منتخب مصر', 'Egypt', ['منتخب مصر', 'egypt national', 'egypt'], ['egypt u', 'women']),
  TeamDef('city', 'مانشستر سيتي', 'Manchester City', ['مانشستر سيتي', 'manchester city', 'man city'], []),
  TeamDef('arsenal', 'أرسنال', 'Arsenal', ['أرسنال', 'arsenal'], []),
  TeamDef('united', 'مانشستر يونايتد', 'Manchester United', ['مانشستر يونايتد', 'manchester united', 'man utd'], []),
  TeamDef('barcelona', 'برشلونة', 'Barcelona', ['برشلونة', 'barcelona', 'barca'], []),
];

final sportsCategoryPattern = RegExp(
  r'sport|bein|ssc|ad\s?sport|abu\s?dhabi|dubai\s?sport|alkass|kass|football|soccer|'
  r'league|liga|premier|champions|uefa|fifa|ontime|on\s?time|arryadia|nba|f1|thmanyah|'
  r'رياض|كور|كوره|كرة|دوري|كأس|كاس|ملاعب|مباريات|ماتش|ثمانية',
  caseSensitive: false,
);

class MatchSlot {
  final TeamDef team;
  final String title;
  final DateTime start;
  final DateTime end;
  final List<MediaItem> channels; // best quality first
  const MatchSlot(this.team, this.title, this.start, this.end, this.channels);

  String get key => '${team.id}:${start.millisecondsSinceEpoch}:${normalizeForSearch(title)}';
  bool isLive(DateTime t) => !t.isBefore(start) && t.isBefore(end);
}

/// Groups live sports channels (FHD/HD/SD copies of the same channel) so the
/// EPG is fetched once per channel and every copy is offered for playback.
class SportsChannels {
  final List<MediaItem> representatives;
  final Map<int, List<MediaItem>> variants; // representative id -> all copies

  SportsChannels(this.representatives, this.variants);

  static SportsChannels load(CatalogRepo catalog, Set<String> hidden, {int max = 350}) {
    final cats = catalog
        .categories(MediaKind.live)
        .where((c) => !hidden.contains('live:${c.id}') && sportsCategoryPattern.hasMatch(c.name))
        .toList();
    final groups = <String, List<MediaItem>>{};
    for (final c in cats) {
      for (final m in catalog.items(MediaKind.live, categoryId: c.id)) {
        groups.putIfAbsent(m.dedupeKey, () => []).add(m);
      }
    }
    final reps = <MediaItem>[];
    final variants = <int, List<MediaItem>>{};
    for (final g in groups.values) {
      g.sort((a, b) => b.quality.compareTo(a.quality));
      reps.add(g.first);
      variants[g.first.id] = g;
      if (reps.length >= max) break;
    }
    return SportsChannels(reps, variants);
  }
}

class MatchFinder {
  /// Finds upcoming / live matches of [teams] in the cached EPG.
  static List<MatchSlot> find(EpgRepo epg, SportsChannels sports, {List<TeamDef> teams = kTeams}) {
    final ids = sports.representatives.map((m) => m.id).toList();
    final byId = {for (final m in sports.representatives) m.id: m};
    final terms = <String>{for (final t in teams) ...t.include}.toList();
    final progs = epg.search(ids, terms);

    final slots = <String, (TeamDef, EpgProgram, List<MediaItem>)>{};
    for (final p in progs) {
      final norm = normalizeForSearch(p.title);
      for (final team in teams) {
        if (!team.matches(norm)) continue;
        // Same match on several channels: group by title + kickoff minute.
        final k = '${team.id}|${normalizeForSearch(displayTitle(p.title))}|${p.start.millisecondsSinceEpoch ~/ 60000}';
        final chans = sports.variants[p.streamId] ?? [if (byId[p.streamId] != null) byId[p.streamId]!];
        final existing = slots[k];
        if (existing == null) {
          slots[k] = (team, p, [...chans]);
        } else {
          for (final c in chans) {
            if (!existing.$3.any((x) => x.id == c.id)) existing.$3.add(c);
          }
        }
      }
    }
    final out = [
      for (final (team, p, chans) in slots.values)
        MatchSlot(team, p.title, p.start, p.end, chans..sort((a, b) => b.quality.compareTo(a.quality))),
    ];
    // Skip replays / studio shows that already ended.
    final now = DateTime.now();
    out.removeWhere((m) => m.end.isBefore(now));
    out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }
}
