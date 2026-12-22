import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/bidi.dart';
import '../../core/layout.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/ui_kit.dart';

/// Global instant search across movies, series and live channels, with a
/// Netflix/UHF-style discovery surface when the field is empty: recent
/// searches, favourite/recent channels and suggestion shelves.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => SearchScreenState();
}

class SearchScreenState extends State<SearchScreen> {
  final _sc = SmoothScrollController();
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  Timer? _debounce;
  List<MediaItem> _results = const [];
  // Hits from the other saved playlists that the active one doesn't have.
  List<PeerResult> _elsewhere = const [];
  MediaKind? _type; // null = all
  bool _searching = false;
  // Bumped on every new search intent; a debounced run whose generation
  // is stale (superseded by showQuery/_rerun/submit/catalog change)
  // must not overwrite newer results.
  int _searchGen = 0;

  // Discovery shelves, computed once and dropped when the catalog changes.
  List<MediaItem>? _topRated;
  List<MediaItem>? _newlyAdded;
  List<MediaItem>? _channelChips;

  AppState get _app => AppState.instance;

  @override
  void initState() {
    super.initState();
    _app.catalogTick.addListener(_onCatalogChanged);
  }

  void _onCatalogChanged() {
    _topRated = _newlyAdded = _channelChips = null;
    if (!mounted) return;
    final q = _ctrl.text;
    if (q.trim().isEmpty) {
      setState(() {});
    } else {
      // Catalog sync or playlist switch: the shown results belong to the
      // old catalog, so rerun the query against the new one.
      _invalidatePending();
      _runSearch(q);
    }
  }

  /// Cancels any debounced run and invalidates its generation.
  void _invalidatePending() {
    _debounce?.cancel();
    _searchGen++;
  }

  void focus() {
    _focus.requestFocus();
    _ctrl.selection = TextSelection(baseOffset: 0, extentOffset: _ctrl.text.length);
  }

  /// Lands here from the command palette's "See all results": adopt the
  /// palette query and run it as a full search.
  void showQuery(String q) {
    _ctrl.text = q;
    _ctrl.selection = TextSelection.collapsed(offset: q.length);
    _record(q);
    _focus.requestFocus();
    _invalidatePending();
    if (q.trim().isEmpty) {
      _onChanged(q);
    } else {
      setState(() => _searching = _results.isEmpty);
      _runSearch(q);
    }
  }

  void _runSearch(String q, [int? gen]) {
    if (!mounted) return;
    final g = gen ?? ++_searchGen;
    if (g != _searchGen) return;
    final results = _app.catalog.search(q);
    final elsewhere = onlyElsewhere(results, _app.searchOtherPlaylists(q));
    if (!mounted || g != _searchGen) return;
    setState(() {
      _results = results;
      _elsewhere = elsewhere;
      _searching = false;
    });
  }

  void _onChanged(String q) {
    _invalidatePending();
    if (q.trim().isEmpty) {
      setState(() {
        _searching = false;
        _results = const [];
        _elsewhere = const [];
      });
      return;
    }
    // Keep showing the previous results while typing; spinner only on first query.
    if (_results.isEmpty && !_searching) setState(() => _searching = true);
    final gen = _searchGen;
    _debounce = Timer(const Duration(milliseconds: 90), () => _runSearch(q, gen));
  }

  /// Recent searches are recorded on submit/selection, never per keystroke.
  void _record(String q) {
    if (q.trim().isEmpty) return;
    _app.prefs.addRecentSearch(q);
  }

  void _open(BuildContext context, MediaItem item) {
    _record(_ctrl.text);
    openItem(context, item);
  }

  void _rerun(String q) {
    _ctrl.text = q;
    _ctrl.selection = TextSelection.collapsed(offset: q.length);
    _record(q);
    _focus.requestFocus();
    _invalidatePending();
    setState(() => _searching = _results.isEmpty);
    _runSearch(q);
  }

  // ------------------------------------------------------------ discovery

  List<MediaItem> get topRated {
    if (_topRated != null) return _topRated!;
    final mixed = [
      ...dedupeItems(
          _app.catalog.items(MediaKind.movie, sort: SortMode.rating, limit: 60).where((m) => m.hasRating),
          limit: 14),
      ...dedupeItems(
          _app.catalog.items(MediaKind.series, sort: SortMode.rating, limit: 60).where((m) => m.hasRating),
          limit: 14),
    ]..sort((a, b) => b.rating.compareTo(a.rating));
    return _topRated = mixed.take(20).toList();
  }

  List<MediaItem> get newlyAdded {
    if (_newlyAdded != null) return _newlyAdded!;
    final mixed = [
      ...dedupeItems(_app.catalog.recent(MediaKind.series, limit: 40), limit: 14),
      ...dedupeItems(_app.catalog.recent(MediaKind.movie, limit: 40), limit: 14),
    ]..sort((a, b) => b.added.compareTo(a.added));
    return _newlyAdded = mixed.take(20).toList();
  }

  /// Favourite channels first, then recently watched ones, deduped.
  List<MediaItem> get channelChips {
    if (_channelChips != null) return _channelChips!;
    final seen = <int>{};
    final out = <MediaItem>[];
    for (final item in [
      ..._app.catalog.favorites().where((m) => m.kind == MediaKind.live),
      ..._app.catalog.byIds(MediaKind.live, _app.prefs.recentLive),
    ]) {
      if (seen.add(item.id)) out.add(item);
      if (out.length >= 12) break;
    }
    return _channelChips = out;
  }

  @override
  void dispose() {
    _app.catalogTick.removeListener(_onCatalogChanged);
    _sc.dispose();
    _debounce?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// "In your other playlists": titles the active playlist doesn't carry,
  /// tagged with the playlist they come from. Opening one switches to it.
  List<PeerResult> get _elsewhereVisible => _elsewhere
      .where((r) => r.item.kind != MediaKind.live && (_type == null || r.item.kind == _type))
      .toList();

  List<Widget> _elsewhereSlivers(S s, double side, bool compact) {
    final items = _elsewhereVisible;
    if (items.isEmpty) return const [];
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side, 28, side, 4),
        sliver: SliverToBoxAdapter(
          child: Text('${s.ar ? 'في البلايليستات التانية' : 'In your other playlists'}  (${items.length})',
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(side, 0, side, 12),
        sliver: SliverToBoxAdapter(
          child: Text(
              s.ar ? 'لما تفتح واحد، سهرة هتنقلك للبلايليست بتاعه' : 'Opening one switches to its playlist',
              style: TextStyle(color: kMuted, fontSize: 13)),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: side),
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: compact ? 150 : 165,
            mainAxisSpacing: 20,
            crossAxisSpacing: compact ? 10 : 16,
            childAspectRatio: 0.56,
          ),
          itemCount: items.length,
          itemBuilder: (c, i) {
            final r = items[i];
            void open() {
              _record(_ctrl.text);
              _app.openFromPlaylist(r, openItem);
            }

            return PosterCard(
                key: ValueKey('elsewhere:${r.account.id}:${r.item.kind.key}:${r.item.id}'),
                item: r.item,
                badge: r.account.name,
                onTap: open,
                otherPlaylist: true);
          },
        ),
      ),
    ];
  }

  /// Exact (or title-prefix) match for the query, best FTS rank first.
  /// Pinned as a wide hero card above the sections.
  MediaItem? _heroFor(String query, List<MediaItem> pool) {
    final q = normalizeForSearch(query);
    if (q.length < 2) return null;
    MediaItem? prefix;
    for (final item in pool) {
      final title = normalizeForSearch(item.title);
      if (title == q) return item;
      if (prefix == null && q.length >= 3 && title.startsWith(q)) prefix = item;
    }
    return prefix;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final side = compact ? 18.0 : 32.0;
    final query = _ctrl.text.trim();
    final searching = query.isNotEmpty;

    var movies = dedupeItems(_results.where((r) => r.kind == MediaKind.movie));
    var series = dedupeItems(_results.where((r) => r.kind == MediaKind.series));
    var live = _results.where((r) => r.kind == MediaKind.live).toList();

    // FTS rank of each result (first occurrence), for hero/section order.
    final rank = <String, int>{};
    for (var i = 0; i < _results.length; i++) {
      rank.putIfAbsent('${_results[i].kind.key}:${_results[i].id}', () => i);
    }
    int rankOf(MediaItem m) => rank['${m.kind.key}:${m.id}'] ?? 1 << 30;

    // Hero: exact/near-exact match, respecting the type filter, removed
    // from its section so it never shows twice.
    MediaItem? hero;
    if (searching && !_searching) {
      final pool = switch (_type) {
        MediaKind.movie => movies,
        MediaKind.series => series,
        MediaKind.live => live,
        null => [...series, ...movies, ...live]..sort((a, b) => rankOf(a).compareTo(rankOf(b))),
      };
      hero = _heroFor(query, pool);
      if (hero != null) {
        movies = movies.where((m) => m != hero).toList();
        series = series.where((m) => m != hero).toList();
        live = live.where((m) => m != hero).toList();
      }
    }

    final visibleCount = switch (_type) {
      MediaKind.series => series.length,
      MediaKind.movie => movies.length,
      MediaKind.live => live.length,
      null => series.length + movies.length + live.length,
    } + (hero == null ? 0 : 1);

    // Sections ordered by their best FTS rank, not a fixed kind order.
    int bestRank(List<MediaItem> items) =>
        items.fold(1 << 30, (best, item) => rankOf(item) < best ? rankOf(item) : best);

    final sections = <(MediaKind, String, List<MediaItem>, bool)>[
      (MediaKind.series, s.series, series, false),
      (MediaKind.movie, s.movies, movies, false),
      (MediaKind.live, s.live, live, true),
    ].where((e) => e.$3.isNotEmpty && (_type == null || _type == e.$1)).toList()
      ..sort((a, b) => bestRank(a.$3).compareTo(bestRank(b.$3)));

    List<Widget> section(String title, List<MediaItem> items, {bool channel = false}) {
      if (items.isEmpty) return const [];
      return [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 24, side, 12),
          sliver: SliverToBoxAdapter(
            child: Text('$title  (${items.length})',
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: side),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: compact ? (channel ? 165 : 150) : (channel ? 210 : 165),
              mainAxisSpacing: channel ? 16 : 20,
              crossAxisSpacing: compact ? 10 : 16,
              childAspectRatio: channel ? 1.25 : 0.56,
            ),
            itemCount: items.length,
            itemBuilder: (c, i) => channel
                ? ChannelCard(
                    key: ValueKey('search:${items[i].kind.key}:${items[i].id}'),
                    item: items[i],
                    onTap: () => _open(c, items[i]))
                : PosterCard(
                    key: ValueKey('search:${items[i].kind.key}:${items[i].id}'),
                    item: items[i],
                    onTap: () => _open(c, items[i])),
          ),
        ),
      ];
    }

    Widget shelf(String title, List<MediaItem> items) => SliverToBoxAdapter(
          child: ShelfRow(
            title: title,
            count: items.length,
            builder: (c, i) => PosterCard(
                key: ValueKey('discover:${items[i].kind.key}:${items[i].id}'),
                item: items[i],
                onTap: () => _open(c, items[i])),
          ),
        );

    return CustomScrollView(
      controller: _sc,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, TopInset.of(context) + 16, side, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s.ar ? 'ابحث في سهرة' : 'Search Sahra',
                    style: TextStyle(fontSize: compact ? 24 : 28, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                TextField(
                  controller: _ctrl,
                  focusNode: _focus,
                  autofocus: false,
                  onChanged: _onChanged,
                  onSubmitted: (q) {
                    _record(q);
                    _invalidatePending();
                    if (q.trim().isNotEmpty) _runSearch(q);
                  },
                  textInputAction: TextInputAction.search,
                  style: TextStyle(fontSize: compact ? 16 : 20, fontWeight: FontWeight.w600),
                  decoration: InputDecoration(
                    hintText: s.searchHint,
                    prefixIcon: const Icon(Icons.search_rounded, size: 26),
                    suffixIcon: _ctrl.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _ctrl.clear();
                              _onChanged('');
                            },
                          ),
                    contentPadding: EdgeInsets.symmetric(vertical: compact ? 14 : 20, horizontal: 16),
                  ),
                ),
                const SizedBox(height: 8),
                if (!compact) Text(s.searchShortcut, style: TextStyle(color: kMuted, fontSize: 12.5)),
                const SizedBox(height: 14),
                Wrap(spacing: 8, children: [
                  for (final (k, label, n) in [
                    (null, s.all, series.length + movies.length + live.length + (hero == null ? 0 : 1)),
                    (MediaKind.series, s.series, series.length + (hero?.kind == MediaKind.series ? 1 : 0)),
                    (MediaKind.movie, s.movies, movies.length + (hero?.kind == MediaKind.movie ? 1 : 0)),
                    (MediaKind.live, s.live, live.length + (hero?.kind == MediaKind.live ? 1 : 0)),
                  ])
                    ChoiceChip(
                      label: Text(!searching ? label : '$label  $n'),
                      selected: _type == k,
                      showCheckmark: false,
                      selectedColor: kAccent,
                      labelStyle: TextStyle(
                        color: _type == k ? kOnAccent : kText,
                        fontWeight: _type == k ? FontWeight.w700 : FontWeight.w600,
                      ),
                      onSelected: (_) => setState(() => _type = k),
                    ),
                ]),
              ],
            ),
          ),
        ),
        if (!searching) ..._discoverySlivers(s, side, compact, shelf)
        else if (_searching)
          // Poster-shaped skeletons: the layout is already there when
          // results land, so nothing jumps.
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side, 24, side, 48),
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: compact ? 150 : 165,
                mainAxisSpacing: 20,
                crossAxisSpacing: compact ? 10 : 16,
                childAspectRatio: 0.56,
              ),
              itemCount: 12,
              itemBuilder: (_, __) => const Skeleton(),
            ),
          )
        else if (visibleCount == 0) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(side, 40, side, 0),
              child: Column(children: [
                Icon(Icons.search_off_rounded, size: 52, color: kAccent.withValues(alpha: 0.6)),
                const SizedBox(height: 12),
                Text(
                  _elsewhereVisible.isNotEmpty
                      ? (s.ar
                          ? 'مش موجود في البلايليست دي، بس لقيناه في بلايليستاتك التانية'
                          : 'Not in this playlist — found in your other playlists')
                      : (s.ar ? 'مفيش نتايج لـ "$query"' : 'No results for "$query"'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted, fontSize: 16),
                ),
                const SizedBox(height: 16),
                Wrap(spacing: 10, alignment: WrapAlignment.center, children: [
                  if (_type != null)
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _type = null),
                      icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
                      label: Text(s.ar ? 'شيل الفلاتر' : 'Clear filters'),
                    ),
                  OutlinedButton.icon(
                    onPressed: () {
                      _ctrl.clear();
                      _onChanged('');
                      _focus.requestFocus();
                    },
                    icon: const Icon(Icons.close_rounded, size: 18),
                    label: Text(s.ar ? 'امسح البحث' : 'Clear search'),
                  ),
                ]),
              ]),
            ),
          ),
          if (_elsewhereVisible.isEmpty && topRated.isNotEmpty) shelf(s.topRated, topRated),
        ] else ...[
          if (hero != null)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(side, 24, side, 0),
              sliver: SliverToBoxAdapter(child: _HeroResult(item: hero, onTap: () => _open(context, hero!))),
            ),
          for (final e in sections) ...section(e.$2, e.$3, channel: e.$4),
        ],
        if (searching && !_searching) ..._elsewhereSlivers(s, side, compact),
        const SliverToBoxAdapter(child: SizedBox(height: 48)),
      ],
    );
  }

  /// Empty-query discovery: recent searches, favourite/recent channels,
  /// top-rated and newly-added shelves.
  List<Widget> _discoverySlivers(
      S s, double side, bool compact, Widget Function(String, List<MediaItem>) shelf) {
    final recents = _app.prefs.recentSearches;
    final chips = channelChips;
    return [
      if (recents.isNotEmpty)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 26, side, 0),
          sliver: SliverToBoxAdapter(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(s.ar ? 'عمليات بحث سابقة' : 'Recent searches',
                      style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                ),
                TextButton.icon(
                  onPressed: () => setState(() => _app.prefs.clearRecentSearches()),
                  icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                  label: Text(s.ar ? 'امسح الكل' : 'Clear'),
                ),
              ]),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final q in recents)
                  ActionChip(
                    avatar: Icon(Icons.history_rounded, size: 17, color: kMuted),
                    label: Text(q),
                    onPressed: () => _rerun(q),
                  ),
              ]),
            ]),
          ),
        ),
      if (chips.isNotEmpty)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(side, 26, side, 0),
          sliver: SliverToBoxAdapter(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(s.ar ? 'قنواتك' : 'Your channels',
                  style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final item in chips)
                  ActionChip(
                    avatar: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: SizedBox(
                        width: 26,
                        height: 26,
                        child: NetImage(item.image, decodeWidth: 64, fit: BoxFit.contain),
                      ),
                    ),
                    label: BidiText(item.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onPressed: () => _open(context, item),
                  ),
              ]),
            ]),
          ),
        ),
      if (topRated.isNotEmpty) shelf(s.topRated, topRated),
      if (newlyAdded.isNotEmpty)
        shelf(s.ar ? 'مضاف حديثاً' : 'Newly added', newlyAdded),
      if (recents.isEmpty && chips.isEmpty && topRated.isEmpty && newlyAdded.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.search_rounded, size: 52, color: kAccent.withValues(alpha: 0.6)),
            const SizedBox(height: 12),
            Text(s.ar ? 'ابحث عن فيلم أو مسلسل أو قناة' : 'Find a movie, series or channel',
                style: TextStyle(color: kMuted, fontSize: 16)),
          ])),
        ),
    ];
  }
}

/// Wide pinned card for an exact/near-exact title match: backdrop art,
/// title, year/rating/genre and a primary action.
class _HeroResult extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  const _HeroResult({required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final compact = MediaQuery.sizeOf(context).width < 600;
    final art = item.backdrop ?? item.image;
    final meta = [
      if (item.year != null) item.year!,
      if (item.hasRating) '★ ${item.rating.toStringAsFixed(1)}',
      if (item.genre != null && item.genre!.isNotEmpty) item.genre!,
      switch (item.kind) {
        MediaKind.movie => s.movies,
        MediaKind.series => s.series,
        MediaKind.live => s.live,
      },
    ].join('  ·  ');
    return Hoverable(
      onTap: onTap,
      radius: BorderRadius.circular(18),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: SizedBox(
          // 190 was 5px short for badge + title + meta + button at phone
          // width (and shorter still with a two-line title); 210 fits both.
          height: compact ? 210 : 240,
          child: Stack(fit: StackFit.expand, children: [
            NetImage(art, decodeWidth: 1100, fallbackText: item.title),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: AlignmentDirectional.centerStart,
                  end: AlignmentDirectional.centerEnd,
                  colors: [Color(0xE6000000), Color(0x66000000), Colors.transparent],
                  stops: [0, 0.55, 1],
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.all(compact ? 18 : 26),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: kAccent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(s.ar ? 'أفضل نتيجة' : 'Top result',
                        style: TextStyle(color: kOnAccent, fontSize: 12, fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(height: 10),
                  // Flexible so a long title ellipsises instead of pushing
                  // the column past the card's fixed height.
                  Flexible(
                    child: BidiText(item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: Colors.white,
                            fontSize: compact ? 24 : 32,
                            fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(height: 6),
                  Text(meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xFFD8D8D8), fontSize: 13.5)),
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    onPressed: onTap,
                    icon: Icon(
                        item.kind == MediaKind.live ? Icons.play_arrow_rounded : Icons.info_rounded,
                        size: 20),
                    label: Text(item.kind == MediaKind.live
                        ? (s.ar ? 'شاهد دلوقتي' : 'Watch now')
                        : s.moreInfo),
                  ),
                ],
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
