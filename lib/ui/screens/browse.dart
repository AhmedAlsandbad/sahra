import 'package:flutter/material.dart';

import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';

/// Category browser for movies / series / live TV.
class BrowseScreen extends StatefulWidget {
  final MediaKind kind;
  const BrowseScreen({super.key, required this.kind});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  final app = AppState.instance;
  List<Category> _cats = const [];
  List<MediaItem> _items = const [];
  String? _cat; // null = all
  SortMode _sort = SortMode.recent;
  String _catFilter = '';
  int _version = -1;
  final _scroll = ScrollController();

  void _reload({bool force = false}) {
    if (!force && _version == app.catalogTick.value) return;
    _version = app.catalogTick.value;
    _cats = app.catalog.categories(widget.kind);
    if (_cat != null && !_cats.any((c) => c.id == _cat)) _cat = null;
    _items = app.catalog.items(widget.kind, categoryId: _cat, sort: _sort);
  }

  void _select(String? cat) {
    setState(() {
      _cat = cat;
      _items = app.catalog.items(widget.kind, categoryId: _cat, sort: _sort);
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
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
      valueListenable: app.catalogTick,
      builder: (context, _, __) {
        _reload();
        return LayoutBuilder(builder: (context, c) {
          final wide = c.maxWidth >= 900;
          return wide
              ? Row(children: [
                  SizedBox(width: 260, child: _categoryList(context)),
                  const VerticalDivider(width: 1, color: kStroke),
                  Expanded(child: _content(context, showDropdown: false)),
                ])
              : _content(context, showDropdown: true);
        });
      },
    );
  }

  Widget _categoryList(BuildContext context) {
    final s = S.of(context);
    final f = normalizeForSearch(_catFilter);
    final cats = f.isEmpty
        ? _cats
        : _cats.where((c) => normalizeForSearch(c.name).contains(f)).toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 24, 14, 10),
          child: TextField(
            onChanged: (v) => setState(() => _catFilter = v),
            decoration: InputDecoration(
              isDense: true,
              hintText: s.filterCategories,
              prefixIcon: const Icon(Icons.filter_list_rounded, size: 20),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.only(bottom: 20),
            itemCount: cats.length + 1,
            itemBuilder: (context, i) {
              final id = i == 0 ? null : cats[i - 1].id;
              final name = i == 0 ? s.all : cats[i - 1].name;
              final active = id == _cat;
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
                child: Material(
                  color: active ? kAccent.withValues(alpha: 0.14) : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _select(id),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Text(name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            color: active ? Colors.white : kMuted,
                            fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                          )),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _content(BuildContext context, {required bool showDropdown}) {
    final s = S.of(context);
    final live = widget.kind == MediaKind.live;
    final catName = _cat == null
        ? s.all
        : _cats.firstWhere((c) => c.id == _cat, orElse: () => Category('', s.all)).name;

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(28, 26, 28, 8),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 16,
              runSpacing: 10,
              children: [
                Text(_title(s), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900)),
                Text('$catName · ${s.items(_items.length)}',
                    style: const TextStyle(color: kMuted, fontSize: 14)),
                if (showDropdown)
                  DropdownButton<String?>(
                    value: _cat,
                    underline: const SizedBox.shrink(),
                    items: [
                      DropdownMenuItem<String?>(value: null, child: Text(s.all)),
                      for (final c in _cats)
                        DropdownMenuItem<String?>(
                            value: c.id,
                            child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 220),
                                child: Text(c.name, overflow: TextOverflow.ellipsis))),
                    ],
                    onChanged: _select,
                  ),
                SegmentedButton<SortMode>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(value: SortMode.recent, label: Text(s.sortRecent)),
                    ButtonSegment(value: SortMode.name, label: Text(s.sortName)),
                    if (!live) ButtonSegment(value: SortMode.rating, label: Text(s.sortRating)),
                  ],
                  selected: {_sort},
                  onSelectionChanged: (v) {
                    _sort = v.first;
                    _select(_cat);
                  },
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(28, 12, 28, 40),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: live ? 210 : 175,
              mainAxisSpacing: live ? 16 : 22,
              crossAxisSpacing: 16,
              childAspectRatio: live ? 1.25 : 0.56,
            ),
            itemCount: _items.length,
            itemBuilder: (context, i) {
              final it = _items[i];
              return live
                  ? ChannelCard(item: it, onTap: () => openItem(context, it))
                  : PosterCard(item: it, onTap: () => openItem(context, it));
            },
          ),
        ),
      ],
    );
  }
}
