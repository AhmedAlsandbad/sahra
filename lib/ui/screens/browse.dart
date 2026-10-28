import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import '../widgets/folder_tile.dart';

/// Movies / Series browser, IPTVnator style: a searchable folder sidebar
/// with counts, and a poster grid for the selected folder.
class BrowseScreen extends StatefulWidget {
  final MediaKind kind;
  const BrowseScreen({super.key, required this.kind});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

const _allId = '__all__';
const _recentId = '__recent__';

class _BrowseScreenState extends State<BrowseScreen> {
  final app = AppState.instance;
  List<Category> _cats = const [];
  Map<String, int> _counts = const {};
  List<MediaItem> _items = const [];
  String _sel = _recentId;
  SortMode _sort = SortMode.recent;
  String _folderFilter = '';
  String _itemFilter = '';
  int _version = -1;
  late bool _sidebarOpen = app.db.getKv('sidebar_${widget.kind.key}') != 'hidden';
  final _scroll = ScrollController();
  final _itemFilterController = TextEditingController();

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(widget.kind)
        .where((c) => !hidden.contains('${widget.kind.key}:${c.id}'))
        .toList();
    _counts = app.catalog.categoryCounts(widget.kind);
    if (_sel != _allId && _sel != _recentId && !_cats.any((c) => c.id == _sel)) _sel = _recentId;
    _load();
  }

  void _load() {
    switch (_sel) {
      case _recentId:
        _items = dedupeItems(app.catalog.recent(widget.kind, limit: 400), limit: 200);
      case _allId:
        final hidden = app.prefs.hiddenSections;
        _items = dedupeItems(app.catalog
            .items(widget.kind, sort: _sort)
            .where((m) => m.categoryId == null || !hidden.contains('${widget.kind.key}:${m.categoryId}')));
      default:
        _items = dedupeItems(app.catalog.items(widget.kind, categoryId: _sel, sort: _sort));
    }
  }

  void _select(String id) {
    setState(() {
      _sel = id;
      _itemFilter = '';
      _itemFilterController.clear();
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _itemFilterController.dispose();
    super.dispose();
  }

  String _title(S s) => widget.kind == MediaKind.movie ? s.movies : s.series;

  String _selName(S s) => switch (_sel) {
        _recentId => s.ar ? 'أضيف حديثاً' : 'Recently added',
        _allId => s.all,
        _ => _cats.firstWhere((c) => c.id == _sel, orElse: () => Category('', s.all)).title,
      };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.layoutTick,
      builder: (context, _, __) => ValueListenableBuilder<int>(
        valueListenable: app.catalogTick,
        builder: (context, _, __) {
          _reload();
          return LayoutBuilder(builder: (context, c) {
            final wide = c.maxWidth >= 860;
            return Padding(
              padding: EdgeInsets.only(top: TopInset.of(context)),
              child: wide
                  ? Row(children: [
                      if (_sidebarOpen)
                        SizedBox(width: 300, child: SidePanel(child: _folders(context))),
                      Expanded(child: _grid(context, compact: !_sidebarOpen, wide: true)),
                    ])
                  : _grid(context, compact: true),
            );
          });
        },
      ),
    );
  }

  Widget _folders(BuildContext context) {
    final s = S.of(context);
    final f = normalizeForSearch(_folderFilter);
    final cats = f.isEmpty ? _cats : _cats.where((c) => normalizeForSearch(c.name).contains(f)).toList();
    final total = _counts.values.fold<int>(0, (a, b) => a + b);

    Widget tile(String id, String label, {IconData? icon, int? count}) => FolderTile(
          label: label,
          icon: icon ?? Icons.folder_rounded,
          count: count,
          active: id == _sel,
          onTap: () => _select(id),
        );

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(22, 18, 14, 4),
        child: Row(children: [
          Text(_title(s), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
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
        child: ListView.builder(
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: cats.length + 3,
          itemBuilder: (context, index) {
            if (index == 0) {
              return tile(_recentId, s.ar ? 'أضيف حديثاً' : 'Recently added', icon: Icons.new_releases_rounded);
            }
            if (index == 1) return tile(_allId, s.all, icon: Icons.apps_rounded, count: total);
            if (index == 2) {
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                child: Divider(height: 1, color: kStroke),
              );
            }
            final c = cats[index - 3];
            return tile(c.id, c.title, count: _counts[c.id]);
          },
        ),
      ),
    ]);
  }

  Widget _grid(BuildContext context, {required bool compact, bool wide = false}) {
    final s = S.of(context);
    final f = normalizeForSearch(_itemFilter);
    final list = f.isEmpty ? _items : _items.where((m) => m.norm.contains(f)).toList();

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 6),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (wide)
                  IconButton(
                    tooltip: _sidebarOpen
                        ? (s.ar ? 'إخفاء الأقسام' : 'Hide categories')
                        : (s.ar ? 'إظهار الأقسام' : 'Show categories'),
                    onPressed: () => setState(() {
                      _sidebarOpen = !_sidebarOpen;
                      app.db.setKv('sidebar_${widget.kind.key}', _sidebarOpen ? 'open' : 'hidden');
                    }),
                    icon: Icon(_sidebarOpen ? Icons.view_sidebar_rounded : Icons.view_sidebar_outlined),
                  ),
                if (compact)
                  DropdownButton<String>(
                    value: _sel,
                    underline: const SizedBox.shrink(),
                    items: [
                      DropdownMenuItem(value: _recentId, child: Text(s.ar ? 'أضيف حديثاً' : 'Recently added')),
                      DropdownMenuItem(value: _allId, child: Text(s.all)),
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
                SizedBox(
                  width: 260,
                  child: TextField(
                    controller: _itemFilterController,
                    onChanged: (v) => setState(() => _itemFilter = v),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: s.ar ? 'دوّر في القسم ده…' : 'Search this folder…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    ),
                  ),
                ),
                if (_sel != _recentId)
                  _SortMenu(
                    value: _sort,
                    live: false,
                    onChanged: (v) {
                      _sort = v;
                      _select(_sel);
                    },
                  ),
              ],
            ),
          ),
        ),
        if (list.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(child: Text(s.noResults, style: const TextStyle(color: kMuted))),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(28, 12, 28, 48),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                mainAxisSpacing: 22,
                crossAxisSpacing: 16,
                childAspectRatio: 0.56,
              ),
              itemCount: list.length,
              itemBuilder: (context, i) {
                final it = list[i];
                return RepaintBoundary(child: PosterCard(item: it, onTap: () => openItem(context, it)));
              },
            ),
          ),
      ],
    );
  }
}

class _SortMenu extends StatelessWidget {
  final SortMode value;
  final bool live;
  final ValueChanged<SortMode> onChanged;
  const _SortMenu({required this.value, required this.live, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    String label(SortMode m) => switch (m) {
          SortMode.recent => s.sortRecent,
          SortMode.name => s.sortName,
          SortMode.rating => s.sortRating,
        };
    return PopupMenuButton<SortMode>(
      initialValue: value,
      onSelected: onChanged,
      color: kSurface2,
      itemBuilder: (_) => [
        for (final m in SortMode.values)
          if (!(live && m == SortMode.rating)) PopupMenuItem(value: m, child: Text(label(m))),
      ],
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: kStroke),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.sort_rounded, size: 18, color: kMuted),
          SizedBox(width: 8),
          Text(label(value)),
        ]),
      ),
    );
  }
}
