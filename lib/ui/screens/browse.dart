import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/genres.dart';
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
import '../widgets/smooth_scroll.dart';
import '../widgets/ui_kit.dart';

/// Movies / Series browser, IPTVnator style: a searchable folder sidebar
/// with counts, and a poster grid for the selected folder.
class BrowseScreen extends StatefulWidget {
  final MediaKind kind;

  /// Open pre-scoped from a home shelf's "see all": a category id, or a
  /// sort over the whole kind when only [initialSort] is given.
  final String? initialCategoryId;
  final SortMode? initialSort;
  const BrowseScreen({super.key, required this.kind, this.initialCategoryId, this.initialSort});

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
  // Folder filter lives in a notifier listened to only by the folder list,
  // so typing in it doesn't rebuild the poster grid.
  final _folderFilter = ValueNotifier<String>('');
  String _itemFilter = '';
  BrowseFilters _filters = const BrowseFilters();
  List<(String, int)> _genres = const [];
  // Poster density: S/M/L grid extent, persisted per playlist DB.
  late String _density = app.db.getKv('browse_density') ?? 'M';
  double get _extent => switch (_density) { 'S' => 140, 'L' => 220, _ => 180 };
  int _version = -1;
  bool _drawer = false;
  final _scroll = SmoothScrollController();
  final _folderScroll = SmoothScrollController();
  final _itemFilterController = TextEditingController();
  Timer? _filterTimer;
  // Normalized category names, rebuilt with [_cats] so the folder filter
  // doesn't re-normalize every name on every keystroke.
  Map<String, String> _catNorm = const {};
  // Scope contents as ordered, de-duplicated ids; grid items are loaded
  // from them a page at a time as the user scrolls. "Recently added" is
  // a full paged scope too (all folders, chosen sort), not a capped list.
  static const _pageSize = 240;
  List<int>? _ids;
  int _next = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialCategoryId != null) {
      _sel = widget.initialCategoryId!;
    } else if (widget.initialSort != null) {
      _sel = _allId;
    }
    if (widget.initialSort != null) _sort = widget.initialSort!;
    _scroll.addListener(_loadMoreOnScroll);
  }

  void _loadMoreOnScroll() {
    final ids = _ids;
    if (!mounted || ids == null || _next >= ids.length || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 800) return;
    setState(_loadPage);
  }

  void _loadPage() {
    final ids = _ids;
    if (ids == null || _next >= ids.length) return;
    final end = _next + _pageSize < ids.length ? _next + _pageSize : ids.length;
    _items.addAll(app.catalog.gridItems(widget.kind, ids.sublist(_next, end)));
    _next = end;
  }

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(widget.kind)
        .where((c) => !hidden.contains('${widget.kind.key}:${c.id}'))
        .toList();
    _catNorm = {for (final c in _cats) c.id: normalizeForSearch(c.name)};
    _counts = app.catalog.categoryCounts(widget.kind);
    _genres = app.catalog.topGenres(widget.kind);
    if (_sel != _allId && _sel != _recentId && !_cats.any((c) => c.id == _sel)) _sel = _recentId;
    _load();
  }

  void _load() {
    final prefix = '${widget.kind.key}:';
    _ids = app.catalog.browseIds(
      widget.kind,
      // Recently added = every folder (hidden included, as before) in
      // the chosen sort, paged like any other scope — no silent cap.
      categoryId: (_sel == _allId || _sel == _recentId) ? null : _sel,
      hiddenCategoryIds: _sel == _allId
          ? [
              for (final h in app.prefs.hiddenSections)
                if (h.startsWith(prefix)) h.substring(prefix.length),
            ]
          : const <String>[],
      sort: _sort,
      filter: _itemFilter,
      filters: _filters,
    );
    _items = <MediaItem>[];
    _next = 0;
    _loadPage();
  }

  void _applyFilters(BrowseFilters f) {
    setState(() {
      _filters = f;
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// Empty-state escape hatch: drop the in-folder search and the chips.
  void _clearSearchAndFilters() {
    _filterTimer?.cancel();
    _itemFilterController.clear();
    setState(() {
      _itemFilter = '';
      _filters = const BrowseFilters();
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _select(String id) {
    _filterTimer?.cancel();
    setState(() {
      _drawer = false;
      _sel = id;
      _itemFilter = '';
      _itemFilterController.clear();
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _filterItems(String value) {
    _filterTimer?.cancel();
    _filterTimer = Timer(const Duration(milliseconds: 90), () {
      if (!mounted) return;
      setState(() {
        _itemFilter = value;
        _load();
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _filterTimer?.cancel();
    _scroll.dispose();
    _folderScroll.dispose();
    _folderFilter.dispose();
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
          return Padding(
            padding: EdgeInsets.only(top: TopInset.of(context)),
            child: FolderDrawerLayout(
              open: _drawer,
              onClose: () => setState(() => _drawer = false),
              panel: SidePanel(child: _folders(context)),
              child: _grid(context),
            ),
          );
        },
      ),
    );
  }

  Widget _folders(BuildContext context) {
    final s = S.of(context);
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
          Text(_title(s), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
        child: TextField(
          onChanged: (v) => _folderFilter.value = v,
          decoration: InputDecoration(
            isDense: true,
            hintText: s.filterCategories,
            prefixIcon: const Icon(Icons.search_rounded, size: 20),
          ),
        ),
      ),
      Expanded(
        child: ValueListenableBuilder<String>(
          valueListenable: _folderFilter,
          builder: (context, filter, _) {
            final f = normalizeForSearch(filter);
            final cats = f.isEmpty
                ? _cats
                : _cats.where((c) => (_catNorm[c.id] ?? normalizeForSearch(c.name)).contains(f)).toList();
            return ListView.builder(
              controller: _folderScroll,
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
            );
          },
        ),
      ),
    ]);
  }

  Widget _grid(BuildContext context) {
    final s = S.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final side = compact ? 18.0 : 28.0;
    final list = _items;
    final total = _ids?.length ?? list.length;

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 16, side, 6),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 16,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FolderButton(label: _selName(s), onTap: () => setState(() => _drawer = true)),
                Text(s.items(total), style: TextStyle(color: kMuted)),
                SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 2 * side).clamp(0.0, 260.0),
                  child: TextField(
                    controller: _itemFilterController,
                    onChanged: _filterItems,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: s.ar ? 'دوّر في القسم ده…' : 'Search this folder…',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    ),
                  ),
                ),
                _SortMenu(
                  value: _sort,
                  live: false,
                  onChanged: (v) {
                    setState(() {
                      _sort = v;
                      _load();
                    });
                    if (_scroll.hasClients) _scroll.jumpTo(0);
                  },
                ),
                _DensityToggle(
                  value: _density,
                  onChanged: (v) => setState(() {
                    _density = v;
                    app.db.setKv('browse_density', v);
                  }),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 2, side, 0),
          sliver: SliverToBoxAdapter(child: _filterChips(s)),
        ),
        if (list.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: Icons.search_off_rounded,
              title: s.noResults,
              message: _itemFilter.trim().isNotEmpty
                  ? (s.ar
                      ? 'مفيش حاجة في القسم ده بتطابق "${_itemFilter.trim()}".'
                      : 'Nothing in this folder matches "${_itemFilter.trim()}".')
                  : _filters.isEmpty
                      ? (s.ar ? 'جرّب كلمة تانية أو قسم تاني.' : 'Try another word or folder.')
                      : (s.ar ? 'جرّب تخفف الفلاتر.' : 'Try loosening the filters.'),
              action: _itemFilter.trim().isEmpty && _filters.isEmpty
                  ? null
                  : OutlinedButton.icon(
                      onPressed: _clearSearchAndFilters,
                      icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
                      label: Text(_itemFilter.trim().isNotEmpty && !_filters.isEmpty
                          ? (s.ar ? 'امسح البحث والفلاتر' : 'Clear search & filters')
                          : _itemFilter.trim().isNotEmpty
                              ? (s.ar ? 'امسح البحث' : 'Clear search')
                              : (s.ar ? 'شيل الفلاتر' : 'Clear filters')),
                    ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 12, side, 48),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: _extent,
                mainAxisSpacing: 22,
                crossAxisSpacing: 16,
                childAspectRatio: 0.56,
              ),
              itemCount: list.length,
              itemBuilder: (context, i) {
                final it = list[i];
                // Grid rows are partial; open details with the full row.
                return RepaintBoundary(
                  key: ValueKey('browse:${it.kind.key}:${it.id}'),
                  child: PosterCard(
                    item: it,
                    // Decode at the density's cell extent, not a fixed size.
                    decodeWidth: _extent,
                    onTap: () => openItem(context, app.catalog.item(it.kind, it.id) ?? it),
                  ),
                );
              },
            ),
          ),
      ],
    );
  }

  Widget _filterChips(S s) {
    final f = _filters;
    Widget chip(String label, bool selected, VoidCallback onTap) => FilterChip(
          label: Text(label),
          selected: selected,
          onSelected: (_) => onTap(),
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
        );
    final decades = [2020, 2010, 2000, 1990, 1980];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        if (!f.isEmpty) ...[
          ActionChip(
            avatar: const Icon(Icons.clear_rounded, size: 16),
            label: Text(s.ar ? 'مسح الفلاتر (${f.activeCount})' : 'Clear filters (${f.activeCount})'),
            onPressed: () => _applyFilters(const BrowseFilters()),
            visualDensity: VisualDensity.compact,
          ),
          const SizedBox(width: 8),
        ],
        for (final (name, _) in _genres) ...[
          chip(genreLabel(name, ar: s.ar), f.genres.contains(name), () {
            final g = Set<String>.of(f.genres);
            g.contains(name) ? g.remove(name) : g.add(name);
            _applyFilters(f.copyWith(genres: g));
          }),
          const SizedBox(width: 6),
        ],
        const SizedBox(width: 6),
        for (final d in decades) ...[
          chip('${d}s', f.decade == d,
              () => _applyFilters(f.decade == d ? f.copyWith(clearDecade: true) : f.copyWith(decade: d))),
          const SizedBox(width: 6),
        ],
        const SizedBox(width: 6),
        chip('★ 7+', f.minRating == 7,
            () => _applyFilters(f.minRating == 7 ? f.copyWith(clearRating: true) : f.copyWith(minRating: 7))),
        const SizedBox(width: 6),
        chip('★ 8+', f.minRating == 8,
            () => _applyFilters(f.minRating == 8 ? f.copyWith(clearRating: true) : f.copyWith(minRating: 8))),
        const SizedBox(width: 6),
        chip(s.ar ? 'لسه ما اتشافش' : 'Unwatched', f.unwatchedOnly,
            () => _applyFilters(f.copyWith(unwatchedOnly: !f.unwatchedOnly))),
        const SizedBox(width: 6),
        chip('4K', f.fourKOnly, () => _applyFilters(f.copyWith(fourKOnly: !f.fourKOnly))),
      ]),
    );
  }
}

class _DensityToggle extends StatelessWidget {
  final String value;
  final ValueChanged<String> onChanged;
  const _DensityToggle({required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Tooltip(
      message: s.ar ? 'حجم الملصقات' : 'Poster size',
      child: SegmentedButton<String>(
      segments: const [
        ButtonSegment(value: 'S', icon: Icon(Icons.grid_view_rounded, size: 16)),
        ButtonSegment(value: 'M', icon: Icon(Icons.grid_view_rounded, size: 19)),
        ButtonSegment(value: 'L', icon: Icon(Icons.grid_view_rounded, size: 22)),
      ],
      selected: {value},
      onSelectionChanged: (v) => onChanged(v.first),
      showSelectedIcon: false,
        style: const ButtonStyle(visualDensity: VisualDensity.compact),
      ),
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
          SortMode.year => s.ar ? 'سنة الإنتاج' : 'Release year',
        };
    return PopupMenuButton<SortMode>(
      initialValue: value,
      onSelected: onChanged,
      color: kSurface2,
      itemBuilder: (_) => [
        for (final m in SortMode.values)
          if (!(live && (m == SortMode.rating || m == SortMode.year))) PopupMenuItem(value: m, child: Text(label(m))),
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
