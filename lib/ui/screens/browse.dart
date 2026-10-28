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
  final _scroll = ScrollController();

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
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _scroll.dispose();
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
                      SizedBox(width: 290, child: _folders(context)),
                      VerticalDivider(width: 1, color: kStroke),
                      Expanded(child: _grid(context, compact: false)),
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
                if (count != null) Text('$count', style: const TextStyle(color: kMuted, fontSize: 12)),
              ]),
            ),
          ),
        ),
      );
    }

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
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            tile(_recentId, s.ar ? 'أضيف حديثاً' : 'Recently added', icon: Icons.new_releases_rounded),
            tile(_allId, s.all, icon: Icons.apps_rounded, count: total),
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

  Widget _grid(BuildContext context, {required bool compact}) {
    final s = S.of(context);
    final f = normalizeForSearch(_itemFilter);
    final list = f.isEmpty ? _items : _items.where((m) => normalizeForSearch(m.name).contains(f)).toList();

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
