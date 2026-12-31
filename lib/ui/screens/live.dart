import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/layout.dart';
import '../../core/minute_tick.dart';
import '../../core/normalize.dart';
import '../../core/smart_names.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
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

enum _LiveView { grid, list }

enum _LiveSort { provider, number, name }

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
  bool _pagedHasMore = false;
  int _pagedTotal = 0;
  int _totalLive = 0;
  // Filtered "All channels" counts, computed at most once per filter and
  // only when the first page doesn't already tell us the total.
  final Map<String, int> _countCache = {};
  Timer? _filterTimer;

  // View + sort, persisted in kv (same pattern as settings toggles).
  late _LiveView _view;
  late _LiveSort _sort;

  // Now/next EPG for list rows: batch-fetched per minute bucket, never
  // queried per row in build. _epgFetched caps how many channels of a huge
  // category we load up front; scrolling extends it.
  final Map<int, List<EpgProgram>> _epgCache = {};
  int _epgMinute = -1;
  int _epgFetched = 0;
  List<MediaItem> _visibleList = const [];

  // Rebuild on the minute so now/next EPG and progress bars roll
  // over while the tab sits open (the EPG cache is minute-bucketed).
  late final MinuteTicker _minuteTicker;

  // Digit-entry zap (type a channel number, pause, it plays).
  String _zapDigits = '';
  bool _zapMiss = false;
  Timer? _zapTimer;

  @override
  void initState() {
    super.initState();
    _view = app.db.getKv('live_view') == 'list' ? _LiveView.list : _LiveView.grid;
    _sort = switch (app.db.getKv('live_sort')) {
      'number' => _LiveSort.number,
      'name' => _LiveSort.name,
      _ => _LiveSort.provider,
    };
    _scroll.addListener(_loadMoreOnScroll);
    _scroll.addListener(_extendEpgOnScroll);
    HardwareKeyboard.instance.addHandler(_onKey);
    _minuteTicker = MinuteTicker(_onMinute);
  }

  void _onMinute() {
    if (!mounted) return;
    try {
      // Inactive tabs get TickerMode off: don't rebuild (or refetch
      // EPG) behind another tab; the next visible minute catches up.
      if (!TickerMode.getNotifier(context).value) return;
    } catch (_) {
      // No TickerMode ancestor (tests): treat as visible.
    }
    setState(() {});
  }

  void _setView(_LiveView v) {
    if (v == _view) return;
    app.db.setKv('live_view', v.name);
    setState(() => _view = v);
  }

  void _setSort(_LiveSort v) {
    if (v == _sort) return;
    app.db.setKv('live_sort', v.name);
    setState(() => _sort = v);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  List<ChannelGroup> _sorted(List<ChannelGroup> groups) {
    if (_sort == _LiveSort.provider) return groups;
    final decorated = [for (var i = 0; i < groups.length; i++) (i, groups[i])];
    decorated.sort((a, b) {
      final c = switch (_sort) {
        _LiveSort.number => (a.$2.primary.channelNum ?? 1 << 30)
            .compareTo(b.$2.primary.channelNum ?? 1 << 30),
        _LiveSort.name => a.$2.primary.norm.compareTo(b.$2.primary.norm),
        _LiveSort.provider => 0,
      };
      return c != 0 ? c : a.$1.compareTo(b.$1); // stable: provider order ties
    });
    return [for (final e in decorated) e.$2];
  }

  /// Batch-loads now/next for the first [_epgFetched] channels of [list]
  /// (one IN query per 400 ids). Cached per minute; rows only read the map.
  void _ensureEpg(List<MediaItem> list) {
    final minute = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    if (minute != _epgMinute) {
      _epgMinute = minute;
      _epgCache.clear();
      _epgFetched = 0;
    }
    if (_epgFetched == 0) _epgFetched = 1000;
    final want = list.take(_epgFetched).map((m) => m.id).where((id) => !_epgCache.containsKey(id)).toList();
    if (want.isEmpty) return;
    final now = DateTime.now();
    final to = now.add(const Duration(hours: 8));
    for (final id in want) {
      _epgCache[id] = const [];
    }
    // One batch query per chunk via the repo (same SQL the guide uses);
    // rows only need now/next/later, so cap at 3 programmes per channel.
    for (var i = 0; i < want.length; i += 400) {
      final chunk = want.sublist(i, i + 400 > want.length ? want.length : i + 400);
      final batch = app.epg.forChannels(chunk, now, to);
      for (final entry in batch.entries) {
        _epgCache[entry.key] = entry.value.take(3).toList();
      }
    }
  }

  void _extendEpgOnScroll() {
    if (!mounted || _view != _LiveView.list || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 1200 || _epgFetched >= _visibleList.length) return;
    setState(() => _epgFetched += 1000);
  }

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent || !mounted) return false;
    // Only while this tab is the visible one (inactive tabs get TickerMode
    // off) and no text field is being typed in.
    try {
      if (!TickerMode.getNotifier(context).value) return false;
    } catch (_) {
      // No TickerMode ancestor (tests): treat as visible.
    }
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext?.findAncestorWidgetOfExactType<EditableText>() != null) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape && _zapDigits.isNotEmpty) {
      _zapTimer?.cancel();
      setState(() {
        _zapDigits = '';
        _zapMiss = false;
      });
      return true;
    }
    final digit = _digitOf(event.logicalKey);
    if (digit == null) return false;
    _zapTimer?.cancel();
    setState(() {
      _zapMiss = false;
      _zapDigits = (_zapDigits + digit).length > 5 ? digit : _zapDigits + digit;
    });
    _zapTimer = Timer(const Duration(milliseconds: 1200), _commitZap);
    return true;
  }

  String? _digitOf(LogicalKeyboardKey k) {
    const digits = [
      LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6, LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    const numpad = [
      LogicalKeyboardKey.numpad0, LogicalKeyboardKey.numpad1, LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.numpad3, LogicalKeyboardKey.numpad4, LogicalKeyboardKey.numpad5,
      LogicalKeyboardKey.numpad6, LogicalKeyboardKey.numpad7, LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad9,
    ];
    final i = digits.indexOf(k);
    if (i >= 0) return '$i';
    final j = numpad.indexOf(k);
    return j >= 0 ? '$j' : null;
  }

  void _commitZap() {
    if (!mounted || _zapDigits.isEmpty) return;
    final n = int.tryParse(_zapDigits);
    var hit = _visibleList.where((m) => m.channelNum == n).firstOrNull;
    // A paged list holds only the rows scrolled so far: look the number up
    // in the whole folder before saying it doesn't exist. _play hands the
    // player the whole folder, so zapping on from there works too.
    if (hit == null && n != null && _isPaged) {
      hit = app.catalog.liveByNumber(n, categoryId: _pagedCategoryId, filter: _channelFilter);
    }
    if (hit == null) {
      setState(() => _zapMiss = true);
      _zapTimer = Timer(const Duration(milliseconds: 900), () {
        if (mounted) {
          setState(() {
            _zapDigits = '';
            _zapMiss = false;
          });
        }
      });
      return;
    }
    setState(() => _zapDigits = '');
    _play(hit, _visibleList);
  }

  /// "All channels" and provider folders page through SQL; favourites and
  /// recents are user-sized lists loaded whole.
  bool get _isPaged => _sel != null && _sel != _favId && _sel != _recentId;
  String? get _pagedCategoryId => _sel == _allId ? null : _sel;

  void _loadMoreOnScroll() {
    if (!mounted || !_isPaged || !_pagedHasMore || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter > 800) return;
    setState(() => _loadPage());
  }

  void _loadPage({bool reset = false}) {
    if (reset) _channels = <MediaItem>[];
    final categoryId = _pagedCategoryId;
    final page = app.catalog.livePage(
      filter: _channelFilter,
      categoryId: categoryId,
      limit: _pageSize + 1,
      after: _channels.isEmpty ? null : _channels.last,
    );
    _channels.addAll(page.take(_pageSize));
    _pagedHasMore = page.length > _pageSize;
    if (_pagedHasMore) {
      // Carry the boundary group: pull in quality variants of loaded
      // channels sitting just past the page end, so a channel doesn't
      // visibly split into two cards (see groupCarryCount).
      final lookahead = app.catalog.livePage(
        filter: _channelFilter,
        categoryId: categoryId,
        limit: 65,
        after: _channels.last,
      );
      final carry = groupCarryCount(_channels, lookahead.take(64).toList());
      if (carry > 0) {
        _channels.addAll(lookahead.take(carry));
        _pagedHasMore = lookahead.length > carry;
      }
    }
    if (reset) {
      if (!_pagedHasMore) {
        _pagedTotal = _channels.length;
      } else if (normalizeForSearch(_channelFilter).isEmpty) {
        _pagedTotal = categoryId == null ? _totalLive : (_counts[categoryId] ?? 0);
      } else {
        _pagedTotal = _countCache['$_sel|$_channelFilter'] ??=
            app.catalog.liveCount(filter: _channelFilter, categoryId: categoryId);
      }
    }
  }

  void _filterChannels(String value) {
    _filterTimer?.cancel();
    _filterTimer = Timer(const Duration(milliseconds: 90), () {
      if (!mounted) return;
      setState(() {
        _channelFilter = value;
        // Paged views filter in SQL; favourites/recents filter in memory.
        if (_isPaged) _loadPage(reset: true);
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
      case _favId:
        _channels = app.catalog.favorites(kind: MediaKind.live);
      case _recentId:
        _channels = app.catalog.byIds(MediaKind.live, app.prefs.recentLive);
      case null:
        _channels = const [];
      default:
        // All channels and provider folders alike: keyset pages, never
        // the whole folder materialised at once.
        _loadPage(reset: true);
    }
  }

  void _select(String id) {
    _filterTimer?.cancel();
    _epgFetched = 0;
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

  /// The list the player zaps through. A paged folder has only the rows
  /// scrolled so far, so the player gets the whole folder (same filter,
  /// grouping and sort): next, previous, its channel list and typed
  /// numbers then reach every channel, also after a far jump by number.
  List<MediaItem> _zapList(MediaItem m, List<MediaItem> list) {
    if (!_isPaged || (!_pagedHasMore && list.any((c) => c.id == m.id))) return list;
    final full = _fullFolder(swapIn: m);
    if (full != null && full.any((c) => c.id == m.id)) return full;
    return list.any((c) => c.id == m.id) ? list : [m];
  }

  /// Every channel of the open folder (with the search filter), grouped
  /// and sorted like the grid, or null on a database error. One indexed
  /// query (category_id, then num): about 0.2 s for 50,000 channels in a test.
  /// [swapIn] replaces its group's best copy, for a typed SD/HD number.
  List<MediaItem>? _fullFolder({MediaItem? swapIn}) {
    try {
      final all = app.catalog.liveAll(filter: _channelFilter, categoryId: _pagedCategoryId);
      return [
        for (final g in _sorted(groupChannels(all)))
          swapIn != null && g.variants.any((v) => v.id == swapIn.id) ? swapIn : g.primary,
      ];
    } catch (_) {
      return null;
    }
  }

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
    playLive(context, m, list: _zapList(m, list));
    if (_sel == _recentId) {
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        if (mounted) setState(_load);
      });
    }
  }

  @override
  void dispose() {
    _minuteTicker.dispose();
    HardwareKeyboard.instance.removeHandler(_onKey);
    _zapTimer?.cancel();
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
    final raw = _isPaged || f.isEmpty ? _channels : _channels.where((m) => m.norm.contains(f)).toList();
    // Smart playlists: one card per channel, its SD/HD/FHD/4K copies grouped.
    final groups = _sorted(_groupsFor(raw));
    final list = [for (final g in groups) g.primary];
    _visibleList = list;
    if (_view == _LiveView.list) _ensureEpg(list);

    return Stack(children: [
      FocusTraversalGroup(
        child: CustomScrollView(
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
                Text(s.items(_isPaged ? _pagedTotal : list.length), style: TextStyle(color: kMuted)),
                if (_isPaged && _pagedHasMore)
                  Text(s.ar ? 'تم تحميل ${list.length}' : '${list.length} loaded', style: TextStyle(color: kMuted, fontSize: 12)),
                OutlinedButton.icon(
                  onPressed: list.isEmpty
                      ? null
                      : () => Navigator.of(context).push(MaterialPageRoute(
                            // The whole folder, not only the rows scrolled so far.
                            builder: (_) => GuideScreen(
                                title: _selName(s),
                                channels: (_isPaged && _pagedHasMore ? _fullFolder() : null) ?? list),
                          )),
                  icon: const Icon(Icons.view_timeline_rounded),
                  label: Text(_isPaged && _pagedHasMore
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
                SegmentedButton<_LiveView>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(visualDensity: VisualDensity.compact),
                  segments: [
                    ButtonSegment(
                      value: _LiveView.grid,
                      icon: const Icon(Icons.grid_view_rounded, size: 18),
                      tooltip: s.ar ? 'شبكة' : 'Grid',
                    ),
                    ButtonSegment(
                      value: _LiveView.list,
                      icon: const Icon(Icons.view_list_rounded, size: 18),
                      tooltip: s.ar ? 'قائمة مع الدليل' : 'List with guide',
                    ),
                  ],
                  selected: {_view},
                  onSelectionChanged: (v) => _setView(v.first),
                ),
                PopupMenuButton<_LiveSort>(
                  tooltip: s.ar ? 'ترتيب القنوات' : 'Sort channels',
                  initialValue: _sort,
                  onSelected: _setSort,
                  itemBuilder: (_) => [
                    for (final (value, label) in [
                      (_LiveSort.provider, s.ar ? 'ترتيب المزوّد' : 'Provider order'),
                      (_LiveSort.number, s.ar ? 'رقم القناة' : 'Channel number'),
                      (_LiveSort.name, s.ar ? 'الاسم' : 'Name'),
                    ])
                      PopupMenuItem(
                        value: value,
                        child: Row(children: [
                          Icon(_sort == value ? Icons.check_rounded : Icons.sort_rounded, size: 18),
                          const SizedBox(width: 10),
                          Text(label),
                        ]),
                      ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      border: Border.all(color: kStroke),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      const Icon(Icons.sort_rounded, size: 18),
                      const SizedBox(width: 8),
                      Text(switch (_sort) {
                        _LiveSort.provider => s.ar ? 'المزوّد' : 'Provider',
                        _LiveSort.number => s.ar ? 'الرقم' : 'Number',
                        _LiveSort.name => s.ar ? 'الاسم' : 'Name',
                      }),
                    ]),
                  ),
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
                : EmptyState(
                    icon: Icons.search_off_rounded,
                    title: s.noResults,
                    message: _channelFilter.isEmpty
                        ? null
                        : (s.ar ? 'مفيش قناة بالاسم ده هنا.' : 'No channel with that name here.'),
                    action: _channelFilter.isEmpty
                        ? null
                        : OutlinedButton.icon(
                            onPressed: () {
                              _channelFilterController.clear();
                              _filterChannels('');
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                            label: Text(s.ar ? 'امسح البحث' : 'Clear search'),
                          ),
                  ),
          )
        else if (_view == _LiveView.list)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 8, side, 48),
            sliver: SliverFixedExtentList.builder(
              itemExtent: 78,
              itemCount: list.length,
              itemBuilder: (c, i) {
                final m = list[i];
                return _ChannelRow(
                  item: m,
                  variants: groups[i].variants,
                  programmes: _epgCache[m.id] ?? const [],
                  favorite: _favs.contains(m.id),
                  ar: s.ar,
                  onTap: () => _play(m, list),
                  onFavorite: () => _toggleFav(m),
                );
              },
            ),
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
        ),
      ),
      if (_zapDigits.isNotEmpty)
        Positioned(
          top: 24,
          left: 0,
          right: 0,
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
              decoration: BoxDecoration(
                color: kScrim,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: _zapMiss ? kLive : kAccent, width: 1.5),
              ),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(_zapDigits,
                      style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w700, color: kOnMedia)),
                ),
                Text(
                  _zapMiss
                      ? (s.ar ? 'مفيش قناة بالرقم ده هنا' : 'No channel with that number here')
                      : (s.ar ? 'استنى لحظة وهيشتغل…' : 'Playing in a moment…'),
                  style: const TextStyle(color: kOnMediaMuted, fontSize: 12),
                ),
              ]),
            ),
          ),
        ),
    ]);
  }
}

/// Dense TiviMate-style channel row: number, logo, name, what's on now
/// (with progress), what's next, quality badge, favourite star on hover.
/// Programmes come from the screen's batch cache — no SQL in build.
class _ChannelRow extends StatefulWidget {
  final MediaItem item;
  final List<MediaItem> variants;
  final List<EpgProgram> programmes;
  final bool favorite;
  final bool ar;
  final VoidCallback onTap;
  final VoidCallback onFavorite;
  const _ChannelRow({
    required this.item,
    required this.variants,
    required this.programmes,
    required this.favorite,
    required this.ar,
    required this.onTap,
    required this.onFavorite,
  });

  @override
  State<_ChannelRow> createState() => _ChannelRowState();
}

class _ChannelRowState extends State<_ChannelRow> {
  bool _hover = false;
  bool _focused = false;

  String _time(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final m = widget.item;
    final now = DateTime.now();
    final current = widget.programmes.where((p) => p.isLiveAt(now)).firstOrNull;
    final next = widget.programmes.where((p) => p.start.isAfter(now)).firstOrNull;
    final fraction = current == null
        ? null
        : (now.difference(current.start).inSeconds /
                current.end.difference(current.start).inSeconds.clamp(1, 1 << 30))
            .clamp(0.0, 1.0);
    final qualities = widget.variants.length > 1
        ? {for (final v in widget.variants) qualityLabel(v.quality)}.join(' · ')
        : qualityLabel(m.quality);
    final radius = BorderRadius.circular(12);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: InkWell(
          borderRadius: radius,
          splashFactory: NoSplash.splashFactory,
          hoverColor: Colors.transparent,
          focusColor: Colors.transparent,
          onFocusChange: (f) => setState(() => _focused = f),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: _hover || _focused ? kSurface2 : Colors.transparent,
              borderRadius: radius,
              border: Border.all(color: _focused ? kAccent : Colors.transparent, width: 1.5),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(children: [
              SizedBox(
                width: 44,
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    m.channelNum?.toString() ?? '—',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: kMuted, fontWeight: FontWeight.w600, fontSize: 15),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 58,
                height: 44,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(color: kSurface, borderRadius: BorderRadius.circular(9)),
                child: NetImage(m.image, fit: BoxFit.contain, decodeWidth: 116, fallbackText: m.title),
              ),
              const SizedBox(width: 14),
              Expanded(
                flex: 3,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text(m.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          border: Border.all(color: kStroke),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(qualities, style: TextStyle(color: kMuted, fontSize: 10.5)),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 3),
                    Text(
                      current?.title ?? (widget.ar ? 'مفيش دليل برامج' : 'No guide data'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: current == null ? kMuted : kText, fontSize: 13),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 2,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (current != null) ...[
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text('${_time(current.start)} – ${_time(current.end)}',
                            style: TextStyle(color: kMuted, fontSize: 12)),
                      ),
                      const SizedBox(height: 5),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(
                          value: fraction,
                          minHeight: 4,
                          backgroundColor: kStroke,
                          color: kAccent,
                        ),
                      ),
                      const SizedBox(height: 5),
                    ],
                    Text(
                      next == null
                          ? ''
                          : '${widget.ar ? 'التالي' : 'Next'}: ${next.title} · ${_time(next.start)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: 40,
                child: (_hover || _focused || widget.favorite)
                    ? IconButton(
                        tooltip: widget.favorite
                            ? (widget.ar ? 'شيل من المفضلة' : 'Remove from favourites')
                            : (widget.ar ? 'أضف للمفضلة' : 'Add to favourites'),
                        icon: Icon(
                          widget.favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                          color: widget.favorite ? kAccent : kMuted,
                          size: 21,
                        ),
                        onPressed: widget.onFavorite,
                      )
                    : null,
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
