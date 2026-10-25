import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import 'home.dart';

/// Series / Movies / Live TV page, streaming-platform style:
/// billboard + section chips; "All" shows one shelf per section,
/// a chosen section shows a full grid.
class BrowseScreen extends StatefulWidget {
  final MediaKind kind;
  BrowseScreen({super.key, required this.kind});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  final app = AppState.instance;
  List<Category> _cats = const [];
  List<MediaItem> _grid = const [];
  List<MediaItem> _featured = const [];
  String? _cat; // null = all sections
  SortMode _sort = SortMode.recent;
  int _version = -1;
  final _scroll = ScrollController();

  bool get _live => widget.kind == MediaKind.live;

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(widget.kind)
        .where((c) => !hidden.contains('${widget.kind.key}:${c.id}'))
        .toList();
    if (_cat != null && !_cats.any((c) => c.id == _cat)) _cat = null;
    if (!_live) {
      final withArt = app.db.raw
          .select('SELECT * FROM items WHERE kind = ? AND backdrop IS NOT NULL ORDER BY added DESC LIMIT 30',
              [widget.kind.key])
          .map(MediaItem.fromRow);
      _featured = dedupeItems(withArt, limit: 5);
      if (_featured.isEmpty) {
        _featured = dedupeItems(app.catalog.recent(widget.kind, limit: 20), limit: 5);
      }
    }
    _loadGrid();
  }

  void _loadGrid() {
    // Live TV always shows a grid; for "All" it lists every channel.
    if (_cat == null && !_live) {
      _grid = const [];
      return;
    }
    _grid = app.catalog.items(widget.kind, categoryId: _cat, sort: _sort);
  }

  void _select(String? cat) {
    setState(() {
      _cat = cat;
      _loadGrid();
    });
    if (_scroll.hasClients && _scroll.offset > 400) {
      _scroll.animateTo(_live ? 0 : 380,
          duration: Duration(milliseconds: 350), curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String _title(S s) => switch (widget.kind) {
        MediaKind.movie => s.movies,
        MediaKind.series => s.series,
        MediaKind.live => s.live,
      };

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: app.layoutTick,
      builder: (context, _, __) => ValueListenableBuilder<int>(
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        _reload();
        final s = S.of(context);
        final inset = TopInset.of(context);
        final showHero = !_live && _featured.isNotEmpty;

        return CustomScrollView(
          controller: _scroll,
          slivers: [
            if (showHero)
              SliverToBoxAdapter(child: HeroCarousel(items: _featured))
            else
              SliverToBoxAdapter(child: SizedBox(height: inset)),

            // ---- title + sort
            SliverPadding(
              padding: EdgeInsets.fromLTRB(32, showHero ? 8 : 12, 32, 0),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    Text(_title(s),
                        style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
                    Spacer(),
                    if (_cat != null || _live) _SortMenu(value: _sort, live: _live, onChanged: (v) {
                      _sort = v;
                      _select(_cat);
                    }),
                  ],
                ),
              ),
            ),

            // ---- section chips
            SliverToBoxAdapter(
              child: SizedBox(
                height: 58,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.fromLTRB(32, 12, 32, 6),
                  itemCount: _cats.length + 1,
                  separatorBuilder: (_, __) => SizedBox(width: 8),
                  itemBuilder: (context, i) {
                    final id = i == 0 ? null : _cats[i - 1].id;
                    final label = i == 0 ? (_live ? s.all : s.allSections) : _cats[i - 1].title;
                    final active = id == _cat;
                    return ChoiceChip(
                      label: Text(label),
                      selected: active,
                      showCheckmark: false,
                      onSelected: (_) => _select(id),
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

            if (_cat == null && !_live)
              // ---- one shelf per section (built lazily as you scroll)
              SliverList.builder(
                itemCount: _cats.length,
                itemBuilder: (context, i) => _SectionShelf(
                  kind: widget.kind,
                  category: _cats[i],
                  onSeeAll: () => _select(_cats[i].id),
                ),
              )
            else ...[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(32, 10, 32, 4),
                sliver: SliverToBoxAdapter(
                  child: Text(s.items(_grid.length),
                      style: TextStyle(color: kMuted, fontSize: 13.5)),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(32, 10, 32, 48),
                sliver: SliverGrid.builder(
                  gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: _live ? 210 : 175,
                    mainAxisSpacing: _live ? 16 : 22,
                    crossAxisSpacing: 16,
                    childAspectRatio: _live ? 1.25 : 0.56,
                  ),
                  itemCount: _grid.length,
                  itemBuilder: (context, i) {
                    final it = _grid[i];
                    return _live
                        ? ChannelCard(item: it, onTap: () => openItem(context, it))
                        : RepaintBoundary(child: PosterCard(item: it, onTap: () => openItem(context, it)));
                  },
                ),
              ),
            ],
            SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        );
      },
    ),
    );
  }
}

class _SectionShelf extends StatefulWidget {
  final MediaKind kind;
  final Category category;
  final VoidCallback onSeeAll;
  const _SectionShelf({required this.kind, required this.category, required this.onSeeAll});

  @override
  State<_SectionShelf> createState() => _SectionShelfState();
}

class _SectionShelfState extends State<_SectionShelf> {
  late final List<MediaItem> items = dedupeItems(
      AppState.instance.catalog.items(widget.kind, categoryId: widget.category.id, limit: 80),
      limit: 30);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final category = widget.category;
    final onSeeAll = widget.onSeeAll;
    if (items.isEmpty) return SizedBox.shrink();
    return Stack(
      children: [
        ShelfRow(
          title: category.title,
          count: items.length,
          builder: (c, i) => PosterCard(item: items[i], onTap: () => openItem(c, items[i])),
        ),
        PositionedDirectional(
          top: 18,
          end: 24,
          child: TextButton(
            onPressed: onSeeAll,
            child: Text('${s.seeAll} ›', style: TextStyle(color: kAccent)),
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
