import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';

/// Sports hub: your teams first, then every sports channel in the package.
class MatchesScreen extends StatefulWidget {
  const MatchesScreen({super.key});

  @override
  State<MatchesScreen> createState() => _MatchesScreenState();
}

class _Team {
  final String nameAr;
  final String nameEn;
  final List<String> aliases;
  const _Team(this.nameAr, this.nameEn, this.aliases);
}

const _teams = [
  _Team('الأهلي', 'Al Ahly', ['الأهلي', 'Al Ahly', 'Ahly']),
  _Team('ريال مدريد', 'Real Madrid', ['ريال مدريد', 'Real Madrid']),
];

final _sportsPattern = RegExp(
  r'sport|bein|ssc|ad\s?sport|abu\s?dhabi|dubai\s?sport|alkass|kass|football|soccer|'
  r'league|liga|premier|champions|uefa|fifa|ontime|on\s?time|arryadia|nba|f1|'
  r'رياض|كور|كوره|كرة|دوري|كأس|كاس|ملاعب|مباريات|ماتش',
  caseSensitive: false,
);

class _MatchesScreenState extends State<MatchesScreen> {
  final app = AppState.instance;
  int _version = -1;
  List<Category> _cats = const [];
  String? _cat;
  List<MediaItem> _channels = const [];
  final Map<String, List<MediaItem>> _teamVod = {};
  final Map<String, List<MediaItem>> _teamLive = {};

  void _reload() {
    if (_version == app.catalogTick.value) return;
    _version = app.catalogTick.value;
    _cats = app.catalog
        .categories(MediaKind.live)
        .where((c) => _sportsPattern.hasMatch(normalizeForSearch(c.name)) || _sportsPattern.hasMatch(c.name))
        .toList();
    if (_cat != null && !_cats.any((c) => c.id == _cat)) _cat = null;
    _loadChannels();

    for (final t in _teams) {
      final found = <MediaItem>[];
      for (final a in t.aliases) {
        found.addAll(app.catalog.search(a, limit: 80));
      }
      final uniq = <String, MediaItem>{};
      for (final m in found) {
        uniq['${m.kind.key}:${m.id}'] = m;
      }
      final all = uniq.values.toList()..sort((a, b) => b.added.compareTo(a.added));
      _teamVod[t.nameEn] = dedupeItems(all.where((m) => m.kind != MediaKind.live), limit: 30);
      _teamLive[t.nameEn] = all.where((m) => m.kind == MediaKind.live).take(20).toList();
    }
  }

  void _loadChannels() {
    if (_cat != null) {
      _channels = app.catalog.items(MediaKind.live, categoryId: _cat);
    } else {
      final out = <MediaItem>[];
      for (final c in _cats) {
        out.addAll(app.catalog.items(MediaKind.live, categoryId: c.id));
        if (out.length > 600) break;
      }
      _channels = out;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        _reload();
        final s = S.of(context);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: TopInset.of(context))),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Row(children: [
                  Text(s.matches, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
                  const SizedBox(width: 10),
                  const Text('⚽', style: TextStyle(fontSize: 26)),
                ]),
              ),
            ),

            // ---- my teams
            for (final t in _teams) ...[
              if ((_teamLive[t.nameEn] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: '${s.ar ? t.nameAr : t.nameEn} · ${s.live}',
                    count: _teamLive[t.nameEn]!.length,
                    height: 170,
                    itemWidth: 200,
                    builder: (c, i) {
                      final m = _teamLive[t.nameEn]![i];
                      return ChannelCard(item: m, onTap: () => openItem(c, m));
                    },
                  ),
                ),
              if ((_teamVod[t.nameEn] ?? const []).isNotEmpty)
                SliverToBoxAdapter(
                  child: ShelfRow(
                    title: s.ar ? t.nameAr : t.nameEn,
                    count: _teamVod[t.nameEn]!.length,
                    builder: (c, i) {
                      final m = _teamVod[t.nameEn]![i];
                      return PosterCard(item: m, onTap: () => openItem(c, m));
                    },
                  ),
                ),
            ],

            // ---- sports channels
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(32, 34, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Text(s.sportsChannels,
                    style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
              ),
            ),
            if (_cats.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Text(s.noSports, style: const TextStyle(color: kMuted)),
                ),
              )
            else ...[
              SliverToBoxAdapter(
                child: SizedBox(
                  height: 58,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(32, 12, 32, 6),
                    itemCount: _cats.length + 1,
                    separatorBuilder: (_, __) => const SizedBox(width: 8),
                    itemBuilder: (context, i) {
                      final id = i == 0 ? null : _cats[i - 1].id;
                      final active = id == _cat;
                      return ChoiceChip(
                        label: Text(i == 0 ? s.all : _cats[i - 1].title),
                        selected: active,
                        showCheckmark: false,
                        onSelected: (_) => setState(() {
                          _cat = id;
                          _loadChannels();
                        }),
                        labelStyle: TextStyle(
                          fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                          color: active ? kOnAccent : Colors.white,
                        ),
                        selectedColor: kAccent,
                        backgroundColor: kSurface2,
                        side: BorderSide(color: active ? kAccent : kStroke),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      );
                    },
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(32, 14, 32, 56),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 210,
                    mainAxisSpacing: 16,
                    crossAxisSpacing: 16,
                    childAspectRatio: 1.25,
                  ),
                  itemCount: _channels.length,
                  itemBuilder: (c, i) => ChannelCard(item: _channels[i], onTap: () => openItem(c, _channels[i])),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}
