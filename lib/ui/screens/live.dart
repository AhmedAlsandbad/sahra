import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/smart_names.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';
import '../widgets/folder_tile.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/ui_kit.dart';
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
const _allId = '__all_channels__';

class _LiveScreenState extends State<LiveScreen> {
  final app = AppState.instance;
  int _version = -1;
  bool _drawer = false;
  List<Category> _cats = const [];
  Map<String, int> _counts = const {};
  Set<int> _favs = {};
  String? _sel;
  List<MediaItem> _channels = const [];
  // Folder filter lives in a notifier listened to only by the folder list,
  // so typing in it doesn't rebuild the channel grid.
  final _folderFilter = ValueNotifier<String>('');
  // Normalized category names, rebuilt with [_cats] so the folder filter
  // doesn't re-normalize every name on every keystroke.
  Map<String, String> _catNorm = const {};
  String _channelFilter = '';
  final _scroll = SmoothScrollController();
  final _folderScroll = SmoothScrollController();
  final _channelFilterController = TextEditingController();
  static const _pageSize = 160;
  bool _allHasMore = false;
  int _allTotal = 0;
  int _totalLive = 0;
  // Filtered "All channels" counts, computed at most once per filter and
  // only when the first page doesn't already tell us the total.
  final Map<String, int> _countCache = {};
  Timer? _filterTimer;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadMoreOnScroll);
  }

  void _loadMoreOnScroll() {
    if (!mounted || _sel != _allId || !_allHasMore || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 800) return;
    setState(() => _loadAllPage());
  }

  void _loadAllPage({bool reset = false}) {
    if (reset) _channels = <MediaItem>[];
    final page = app.catalog.livePage(
      filter: _channelFilter,
      limit: _pageSize + 1,
      after: _channels.isEmpty ? null : _channels.last,
    );
    _channels.addAll(page.take(_pageSize));
    _allHasMore = page.length > _pageSize;
    if (reset) {
      if (!_allHasMore) {
        _allTotal = _channels.length;
      } else if (normalizeForSearch(_channelFilter).isEmpty) {
        _allTotal = _totalLive;
      } else {
        _allTotal = _countCache[_channelFilter] ??= app.catalog.liveCount(filter: _channelFilter);
      }
    }
  }

  void _filterChannels(String value) {
    _filterTimer?.cancel();
    _filterTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() {
        _channelFilter = value;
        if (_sel == _allId) _loadAllPage(reset: true);
      });
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
  }

  void _reload() {
    final v = app.catalogTick.value * 1000 + app.layoutTick.value;
    if (_version == v) return;
    _version = v;
    final hidden = app.prefs.hiddenSections;
    _cats = app.catalog
        .categories(MediaKind.live)
        .where((c) => !hidden.contains('live:${c.id}'))
        .toList();
    _catNorm = {for (final c in _cats) c.id: normalizeForSearch(c.name)};
    _counts = app.catalog.categoryCounts(MediaKind.live);
    _totalLive = app.catalog.liveCount();
    _countCache.clear();
    _favs = app.catalog.favoriteIds(MediaKind.live);
    if (_sel != null && _sel != _favId && _sel != _recentId && _sel != _allId && !_cats.any((c) => c.id == _sel)) _sel = null;
    _sel ??= app.prefs.recentLive.isNotEmpty
        ? _recentId
        : (_favs.isNotEmpty ? _favId : _allId);
    _load();
  }

  void _load() {
    switch (_sel) {
      case _allId:
        _loadAllPage(reset: true);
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
    _filterTimer?.cancel();
    setState(() {
      _drawer = false;
      _sel = id;
      _channelFilter = '';
      _channelFilterController.clear();
      _load();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  // Grouping is memoised per channel list and Smart names setting.
  List<MediaItem>? _groupSrc;
  int _groupLen = -1;
  bool _groupSmart = true;
  List<ChannelGroup> _groups = const [];

  List<ChannelGroup> _groupsFor(List<MediaItem> raw) {
    // "All channels" grows in place while paging, so compare lengths too.
    if (!identical(raw, _groupSrc) || raw.length != _groupLen || _groupSmart != SmartNames.enabled) {
      _groupSrc = raw;
      _groupLen = raw.length;
      _groupSmart = SmartNames.enabled;
      _groups = groupChannels(raw);
    }
    return _groups;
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
    _folderScroll.dispose();
    _folderFilter.dispose();
    _filterTimer?.cancel();
    _channelFilterController.dispose();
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

  String _selName(S s) {
    if (_sel == _favId) return s.favorites;
    if (_sel == _recentId) return s.recentChannels;
    if (_sel == _allId) return s.ar ? 'كل القنوات' : 'All channels';
    return _cats.firstWhere((c) => c.id == _sel, orElse: () => Category('', s.live)).title;
  }

  Widget _folders(BuildContext context) {
    final s = S.of(context);
    final recent = app.prefs.recentLive.length;

    Widget tile(String id, String label, {IconData? icon, int? count}) => FolderTile(
          label: label,
          icon: icon ?? Icons.folder_rounded,
          count: count,
          active: id == _sel,
          onTap: () => _select(id),
        );

    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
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
              itemCount: cats.length + 4,
              itemBuilder: (context, index) {
                if (index == 0) return tile(_allId, s.ar ? 'كل القنوات' : 'All channels', icon: Icons.live_tv_rounded, count: _totalLive);
                if (index == 1) return tile(_favId, s.favorites, icon: Icons.star_rounded, count: _favs.length);
                if (index == 2) return tile(_recentId, s.recentChannels, icon: Icons.history_rounded, count: recent);
                if (index == 3) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
                    child: Divider(height: 1, color: kStroke),
                  );
                }
                final category = cats[index - 4];
                return tile(category.id, category.title, count: _counts[category.id]);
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
    final f = normalizeForSearch(_channelFilter);
    final raw = _sel == _allId || f.isEmpty ? _channels : _channels.where((m) => m.norm.contains(f)).toList();
    // Smart playlists: one card per channel, its SD/HD/FHD/4K copies grouped.
    final groups = _groupsFor(raw);
    final list = [for (final g in groups) g.primary];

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
                Text(s.items(_sel == _allId ? _allTotal : list.length), style: TextStyle(color: kMuted)),
                if (_sel == _allId && _allHasMore)
                  Text(s.ar ? 'تم تحميل ${list.length}' : '${list.length} loaded', style: TextStyle(color: kMuted, fontSize: 12)),
                OutlinedButton.icon(
                  onPressed: list.isEmpty
                      ? null
                      : () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => GuideScreen(title: _selName(s), channels: list),
                          )),
                  icon: const Icon(Icons.view_timeline_rounded),
                  label: Text(_sel == _allId && _allHasMore
                      ? (s.ar ? 'دليل القنوات المحمّلة' : 'Guide for loaded channels')
                      : (s.ar ? 'دليل البرامج' : 'TV guide')),
                ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => MultiviewScreen(initial: list.take(2).toList(), pool: list),
                  )),
                  icon: const Icon(Icons.grid_view_rounded),
                  label: Text(s.ar ? 'مشاهدة متعددة' : 'Multiview'),
                ),
                SizedBox(
                  width: (MediaQuery.sizeOf(context).width - 2 * side).clamp(0.0, 260.0),
                  child: TextField(
                    controller: _channelFilterController,
                    onChanged: _filterChannels,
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
            child: _sel == _favId
                ? EmptyState(
                    icon: Icons.star_outline_rounded,
                    title: s.ar ? 'مفيش قنوات مفضلة لسه' : 'No favourite channels yet',
                    message: s.favHint,
                  )
                : EmptyState(icon: Icons.search_off_rounded, title: s.noResults),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 12, side, 48),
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
                return ChannelCard(
                  item: m,
                  variants: groups[i].variants,
                  onPlayVariant: (v) => _play(v, list),
                  favorite: _favs.contains(m.id),
                  onTap: () => _play(m, list),
                  onFavorite: () => _toggleFav(m),
                  onGuide: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => GuideScreen(title: m.title, channels: [m]))),
                );
              },
            ),
          ),
      ],
    );
  }
}
