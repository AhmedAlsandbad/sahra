import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import 'guide.dart';
import 'multiview.dart';

/// Live TV with a TiviMate-style folder sidebar:
/// Favorites, Recently watched, then every section with its channel count.
class LiveScreen extends StatefulWidget {
  const LiveScreen({super.key});

  @override
  State<LiveScreen> createState() => _LiveScreenState();
}

const _favId = '__fav__';
const _recentId = '__recent__';

class _LiveScreenState extends State<LiveScreen> {
  final app = AppState.instance;
  int _version = -1;
  List<Category> _cats = const [];
  Map<String, int> _counts = const {};
  Set<int> _favs = {};
  String? _sel;
  List<MediaItem> _channels = const [];
  String _folderFilter = '';
  String _channelFilter = '';
  final _scroll = ScrollController();

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(MediaKind.live)
        .where((c) => !hidden.contains('live:${c.id}'))
        .toList();
    _counts = app.catalog.categoryCounts(MediaKind.live);
    _favs = app.catalog.favoriteIds(MediaKind.live);
    _sel ??= app.prefs.recentLive.isNotEmpty
        ? _recentId
        : (_favs.isNotEmpty ? _favId : (_cats.isNotEmpty ? _cats.first.id : null));
    _load();
  }

  void _load() {
    switch (_sel) {
      case _favId:
        _channels = app.catalog.favorites().where((m) => m.kind == MediaKind.live).toList();
      case _recentId:
        _channels = app.catalog.byIds(MediaKind.live, app.prefs.recentLive);
      case null:
        _channels = const [];
      default:
        _channels = app.catalog.items(MediaKind.live, categoryId: _sel);
    }
  }

  void _select(String id) {
    setState(() {
      _sel = id;
      _channelFilter = '';
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _toggleFav(MediaItem m) {
    final on = app.catalog.toggleFavorite(MediaKind.live, m.id);
    setState(() {
      on ? _favs.add(m.id) : _favs.remove(m.id);
      if (_sel == _favId) _load();
    });
  }

  void _play(MediaItem m, List<MediaItem> list) {
    playLive(context, m, list: list);
    if (_sel == _recentId) {
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        if (mounted) setState(_load);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) => ValueListenableBuilder<int>(
        valueListenable: app.layoutTick,
        builder: (context, _, __) {
          _reload();
          return LayoutBuilder(builder: (context, c) {
            final wide = c.maxWidth >= 860;
            return Padding(
              padding: EdgeInsets.only(top: TopInset.of(context)),
              child: wide
                  ? Row(children: [
                      SizedBox(width: 290, child: _folders(context)),
                      VerticalDivider(width: 1, color: kStroke),
                      Expanded(child: _grid(context, compactHeader: false)),
                    ])
                  : _grid(context, compactHeader: true),
            );
          });
        },
      ),
    );
  }

  String _selName(S s) {
    if (_sel == _favId) return s.favorites;
    if (_sel == _recentId) return s.recentChannels;
    return _cats.firstWhere((c) => c.id == _sel, orElse: () => Category('', s.live)).title;
  }

  Widget _folders(BuildContext context) {
    final s = S.of(context);
    final f = normalizeForSearch(_folderFilter);
    final cats = f.isEmpty ? _cats : _cats.where((c) => normalizeForSearch(c.name).contains(f)).toList();
    final recent = app.prefs.recentLive.length;

    Widget tile(String id, String label, {IconData? icon, int? count}) {
      final active = id == _sel;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
        child: Material(
          color: active ? kAccent.withValues(alpha: 0.16) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _select(id),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(children: [
                Icon(icon ?? Icons.folder_rounded, size: 19, color: active ? kAccent : kMuted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        color: active ? Colors.white : const Color(0xD9FFFFFF),
                        fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                      )),
                ),
                if (count != null)
                  Text('$count', style: const TextStyle(color: kMuted, fontSize: 12)),
              ]),
            ),
          ),
        ),
      );
    }

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        child: TextField(
          onChanged: (v) => setState(() => _folderFilter = v),
          decoration: InputDecoration(
            isDense: true,
            hintText: s.filterCategories,
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
          ),
        ),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            tile(_favId, s.favorites, icon: Icons.star_rounded, count: _favs.length),
            tile(_recentId, s.recentChannels, icon: Icons.history_rounded, count: recent),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Divider(height: 1, color: kStroke),
            ),
            for (final c in cats) tile(c.id, c.title, count: _counts[c.id]),
          ],
        ),
      ),
    ]);
  }

  Widget _grid(BuildContext context, {required bool compactHeader}) {
    final s = S.of(context);
    final f = normalizeForSearch(_channelFilter);
    final list = f.isEmpty ? _channels : _channels.where((m) => normalizeForSearch(m.name).contains(f)).toList();

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(28, 16, 28, 6),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (compactHeader)
                  DropdownButton<String>(
                    value: _sel,
                    underline: const SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: _favId, child: Text(s.favorites)),
                      DropdownMenuItem(value: _recentId, child: Text(s.recentChannels)),
                      for (final c in _cats)
                        DropdownMenuItem(value: c.id, child: Text(c.title, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: (v) {
                      if (v != null) _select(v);
                    },
                  )
                else
                  Text(_selName(s), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w900)),
                Text(s.items(list.length), style: const TextStyle(color: kMuted)),
                OutlinedButton.icon(
                  onPressed: list.isEmpty
                      ? null
                      : () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => GuideScreen(title: _selName(s), channels: list),
                          )),
                  icon: const Icon(Icons.view_timeline_rounded),
                  label: Text(s.ar ? 'دليل البرامج' : 'TV guide'),
                ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => MultiviewScreen(initial: list.take(2).toList(), pool: list),
                  )),
                  icon: const Icon(Icons.grid_view_rounded),
                  label: Text(s.ar ? 'مشاهدة متعددة' : 'Multiview'),
                ),
                SizedBox(
                  width: 260,
                  child: TextField(
                    onChanged: (v) => setState(() => _channelFilter = v),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: s.ar ? 'دوّر على قناة هنا…' : 'Find a channel…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (list.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                _sel == _favId ? s.favHint : s.noResults,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted),
              ),
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(28, 10, 28, 48),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 200,
                mainAxisSpacing: 14,
                crossAxisSpacing: 14,
                childAspectRatio: 1.2,
              ),
              itemCount: list.length,
              itemBuilder: (c, i) {
                final m = list[i];
                return RepaintBoundary(
                  child: ChannelCard(
                    item: m,
                    favorite: _favs.contains(m.id),
                    onTap: () => _play(m, list),
                    onFavorite: () => _toggleFav(m),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }
}
