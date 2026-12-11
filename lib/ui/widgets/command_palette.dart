import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/bidi.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import 'cached_image.dart';
import 'mac_icons.dart';

/// Quick actions the palette can trigger; the shell owns what they do
/// (tab switches, pushing screens, refreshing the library).
enum PaletteAction { home, guide, live, movies, series, settings, customizeHome, refreshLibrary }

typedef PaletteActionCallback = void Function(PaletteAction action);
typedef PaletteOpenCallback = void Function(MediaItem item, String query);
typedef PaletteSeeAllCallback = void Function(String query);

/// Opens the ⌘K / Ctrl+K command palette over the current screen: instant
/// FTS results grouped by kind, recent searches and favourite channels when
/// the field is empty, and quick navigation actions. The Search tab stays
/// as the full-results surface ("See all results" lands there).
Future<void> showCommandPalette(
  BuildContext context, {
  required PaletteActionCallback onAction,
  required PaletteOpenCallback onOpenItem,
  required PaletteSeeAllCallback onSeeAll,
}) async {
  final previousFocus = FocusManager.instance.primaryFocus;
  final reduceMotion = MediaQuery.disableAnimationsOf(context);
  final acted = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: true,
    barrierLabel: S.of(context).search,
    barrierColor: Colors.black.withValues(alpha: 0.55),
    transitionDuration: reduceMotion ? Duration.zero : const Duration(milliseconds: 160),
    pageBuilder: (context, _, __) => _CommandPalette(
      onAction: onAction,
      onOpenItem: onOpenItem,
      onSeeAll: onSeeAll,
    ),
    transitionBuilder: (context, animation, _, child) {
      if (reduceMotion) return child;
      final curved = CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, -0.02), end: Offset.zero).animate(curved),
          child: child,
        ),
      );
    },
  );
  // Closing without acting (Esc / backdrop) hands focus back to whatever
  // had it; acting navigates, so the destination owns focus instead.
  if (acted != true && previousFocus != null && previousFocus.canRequestFocus) {
    previousFocus.requestFocus();
  }
}

enum _EntryKind { header, item, action, recent, seeAll, message }

class _Entry {
  final _EntryKind kind;
  final String? header;
  final MediaItem? item;
  final PaletteAction? action;
  final String? recent;
  const _Entry.header(this.header)
      : kind = _EntryKind.header,
        item = null,
        action = null,
        recent = null;
  const _Entry.item(this.item)
      : kind = _EntryKind.item,
        header = null,
        action = null,
        recent = null;
  const _Entry.action(this.action)
      : kind = _EntryKind.action,
        header = null,
        item = null,
        recent = null;
  const _Entry.recent(this.recent)
      : kind = _EntryKind.recent,
        header = null,
        item = null,
        action = null;
  const _Entry.seeAll()
      : kind = _EntryKind.seeAll,
        header = null,
        item = null,
        action = null,
        recent = null;
  const _Entry.message(this.header)
      : kind = _EntryKind.message,
        item = null,
        action = null,
        recent = null;

  bool get selectable => kind != _EntryKind.header && kind != _EntryKind.message;
  double get height => kind == _EntryKind.header ? 34 : 56;
}

class _ActionDef {
  final PaletteAction action;
  final IconData icon;
  final String ar;
  final String en;
  final String keywords;
  const _ActionDef(this.action, this.icon, this.ar, this.en, this.keywords);
}

const _actions = [
  _ActionDef(PaletteAction.home, Icons.home_rounded, 'الرئيسية', 'Go to Home', 'home main رئيسية'),
  _ActionDef(PaletteAction.guide, Icons.view_timeline_rounded, 'دليل البرامج', 'TV Guide', 'guide epg دليل برامج'),
  _ActionDef(PaletteAction.live, Icons.live_tv_rounded, 'البث المباشر', 'Live TV', 'live channels بث قنوات مباشر'),
  _ActionDef(PaletteAction.movies, Icons.movie_rounded, 'الأفلام', 'Movies', 'movies films افلام'),
  _ActionDef(PaletteAction.series, Icons.video_library_rounded, 'المسلسلات', 'Series', 'series shows مسلسلات'),
  _ActionDef(PaletteAction.customizeHome, Icons.dashboard_customize_rounded, 'تخصيص الرئيسية',
      'Customize home', 'customize home rows تخصيص صفوف'),
  _ActionDef(PaletteAction.refreshLibrary, Icons.refresh_rounded, 'تحديث المكتبة', 'Refresh library',
      'refresh sync update library تحديث مكتبة'),
  _ActionDef(PaletteAction.settings, Icons.tune_rounded, 'الإعدادات', 'Settings', 'settings preferences اعدادات'),
];

class _CommandPalette extends StatefulWidget {
  final PaletteActionCallback onAction;
  final PaletteOpenCallback onOpenItem;
  final PaletteSeeAllCallback onSeeAll;
  const _CommandPalette({required this.onAction, required this.onOpenItem, required this.onSeeAll});

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final _ctrl = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  Timer? _debounce;
  int _searchToken = 0;
  bool _searching = false;
  List<MediaItem> _live = const [];
  List<MediaItem> _movies = const [];
  List<MediaItem> _series = const [];
  List<MediaItem> _favouriteChannels = const [];
  int _selected = 0; // index into the selectable entries

  AppState get _app => AppState.instance;
  String get _query => _ctrl.text.trim();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    // Favourite channels first, then recently watched, deduped — the same
    // zero-state channels the Search tab shows.
    final seen = <int>{};
    final channels = <MediaItem>[];
    for (final item in [
      ..._app.catalog.favorites().where((m) => m.kind == MediaKind.live),
      ..._app.catalog.byIds(MediaKind.live, _app.prefs.recentLive),
    ]) {
      if (seen.add(item.id)) channels.add(item);
      if (channels.length >= 6) break;
    }
    _favouriteChannels = channels;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _debounce?.cancel();
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ entries

  List<_Entry> _entries(S s) {
    final q = _query;
    if (q.isEmpty) {
      final recents = _app.prefs.recentSearches.take(5).toList();
      return [
        if (recents.isNotEmpty) ...[
          _Entry.header(s.ar ? 'عمليات بحث سابقة' : 'Recent searches'),
          for (final r in recents) _Entry.recent(r),
        ],
        if (_favouriteChannels.isNotEmpty) ...[
          _Entry.header(s.ar ? 'قنواتك' : 'Your channels'),
          for (final item in _favouriteChannels) _Entry.item(item),
        ],
        _Entry.header(s.ar ? 'إجراءات سريعة' : 'Quick actions'),
        for (final a in _actions) _Entry.action(a.action),
      ];
    }
    final nq = normalizeForSearch(q);
    final matchingActions = _actions.where((a) {
      final haystack = normalizeForSearch('${a.ar} ${a.en} ${a.keywords}');
      return nq.isNotEmpty && haystack.contains(nq);
    }).toList();
    final hasResults = _live.isNotEmpty || _movies.isNotEmpty || _series.isNotEmpty;
    return [
      if (matchingActions.isNotEmpty) ...[
        _Entry.header(s.ar ? 'إجراءات سريعة' : 'Quick actions'),
        for (final a in matchingActions) _Entry.action(a.action),
      ],
      if (_live.isNotEmpty) ...[
        _Entry.header(s.live),
        for (final item in _live) _Entry.item(item),
      ],
      if (_movies.isNotEmpty) ...[
        _Entry.header(s.movies),
        for (final item in _movies) _Entry.item(item),
      ],
      if (_series.isNotEmpty) ...[
        _Entry.header(s.series),
        for (final item in _series) _Entry.item(item),
      ],
      if (!hasResults && !_searching)
        _Entry.message(s.ar ? 'مفيش نتايج لـ "$q"' : 'No results for "$q"'),
      const _Entry.seeAll(),
    ];
  }

  List<_Entry> _selectable(S s) => _entries(s).where((e) => e.selectable).toList();

  // ------------------------------------------------------------ search

  void _onChanged(String value) {
    _debounce?.cancel();
    final token = ++_searchToken;
    if (value.trim().isEmpty) {
      setState(() {
        _searching = false;
        _live = _movies = _series = const [];
        _selected = 0;
      });
      return;
    }
    if (!_searching) setState(() => _searching = true);
    _debounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted || token != _searchToken) return;
      // FTS lookup runs here, in the debounce callback — never in build().
      final results = _app.catalog.search(value.trim(), limit: 120);
      if (!mounted || token != _searchToken) return;
      setState(() {
        _searching = false;
        _live = results.where((r) => r.kind == MediaKind.live).take(5).toList();
        _movies = dedupeItems(results.where((r) => r.kind == MediaKind.movie), limit: 5);
        _series = dedupeItems(results.where((r) => r.kind == MediaKind.series), limit: 5);
        _selected = 0;
      });
      _scrollToSelected();
    });
  }

  void _rerunRecent(String q) {
    _ctrl.text = q;
    _ctrl.selection = TextSelection.collapsed(offset: q.length);
    _focus.requestFocus();
    _onChanged(q);
  }

  // ------------------------------------------------------------ keyboard

  bool _onKey(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    final key = event.logicalKey;
    final meta = HardwareKeyboard.instance.isMetaPressed;
    final control = HardwareKeyboard.instance.isControlPressed;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.of(context).pop(false);
      return true;
    }
    if (key == LogicalKeyboardKey.keyK && (meta || control)) {
      // ⌘K again toggles the palette closed.
      Navigator.of(context).pop(false);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      final count = _selectable(S.of(context)).length;
      if (count == 0) return true;
      setState(() {
        _selected = (_selected + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) % count;
        if (_selected < 0) _selected += count;
      });
      _scrollToSelected();
      return true;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _activateSelected();
      return true;
    }
    return false;
  }

  void _scrollToSelected() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final entries = _entries(S.of(context));
      var selectableSeen = -1;
      var offset = 0.0;
      for (final e in entries) {
        if (e.selectable) selectableSeen++;
        if (selectableSeen == _selected && e.selectable) break;
        offset += e.height;
      }
      final viewport = _scroll.position.viewportDimension;
      final target = (offset - viewport / 2 + 28)
          .clamp(_scroll.position.minScrollExtent, _scroll.position.maxScrollExtent);
      if ((_scroll.offset - target).abs() < 1) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(target);
      } else {
        unawaited(_scroll.animateTo(target,
            duration: const Duration(milliseconds: 140), curve: Curves.easeOutCubic));
      }
    });
  }

  // ------------------------------------------------------------ actions

  void _activate(_Entry entry) {
    switch (entry.kind) {
      case _EntryKind.item:
        final item = entry.item!;
        final q = _query;
        Navigator.of(context).pop(true);
        widget.onOpenItem(item, q);
      case _EntryKind.action:
        Navigator.of(context).pop(true);
        widget.onAction(entry.action!);
      case _EntryKind.recent:
        _rerunRecent(entry.recent!);
      case _EntryKind.seeAll:
        final q = _query;
        Navigator.of(context).pop(true);
        widget.onSeeAll(q);
      case _EntryKind.header || _EntryKind.message:
        break;
    }
  }

  void _activateSelected() {
    final selectable = _selectable(S.of(context));
    if (selectable.isEmpty) return;
    _activate(selectable[_selected.clamp(0, selectable.length - 1)]);
  }

  // ------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final size = MediaQuery.sizeOf(context);
    final entries = _entries(s);
    var selectableIndex = -1;
    final indexByEntry = <int, int>{};
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].selectable) indexByEntry[i] = ++selectableIndex;
    }
    final width = size.width < 672 ? size.width - 32 : 640.0;
    return SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(top: size.height * 0.12, left: 16, right: 16),
          child: Material(
            color: kSurface,
            elevation: 24,
            shadowColor: Colors.black.withValues(alpha: 0.5),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: kStroke),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: width,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: size.height * 0.7),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 14, 8),
                    child: Row(children: [
                      Icon(macIcon(Icons.search_rounded), size: 24, color: kMuted),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          controller: _ctrl,
                          focusNode: _focus,
                          autofocus: true,
                          onChanged: _onChanged,
                          textInputAction: TextInputAction.search,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                          decoration: InputDecoration(
                            hintText: s.ar
                                ? 'ابحث عن قناة أو فيلم أو مسلسل…'
                                : 'Search channels, movies, series…',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            contentPadding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ),
                      if (_searching)
                        SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: kAccent),
                        )
                      else
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(6),
                            color: kFg.withValues(alpha: 0.08),
                            border: Border.all(color: kFg.withValues(alpha: 0.12)),
                          ),
                          child: Text('esc',
                              style: TextStyle(color: kMuted, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                    ]),
                  ),
                  Divider(height: 1, color: kStroke),
                  Flexible(
                    child: ListView.builder(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: entries.length,
                      itemBuilder: (context, i) {
                        final entry = entries[i];
                        final entryIndex = indexByEntry[i];
                        final selected = entryIndex == _selected;
                        return SizedBox(
                          height: entry.height,
                          child: switch (entry.kind) {
                            _EntryKind.header => Padding(
                                padding: const EdgeInsets.fromLTRB(18, 12, 18, 4),
                                child: Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Text(entry.header!,
                                      style: TextStyle(
                                          color: kMuted, fontSize: 12.5, fontWeight: FontWeight.w700)),
                                ),
                              ),
                            _EntryKind.message => Center(
                                child: Text(entry.header!,
                                    style: TextStyle(color: kMuted, fontSize: 15))),
                            _ => _row(s, entry, selected, () {
                                if (entryIndex != null && entryIndex != _selected) {
                                  setState(() => _selected = entryIndex);
                                }
                              }),
                          },
                        );
                      },
                    ),
                  ),
                  Divider(height: 1, color: kStroke),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 9, 18, 11),
                    child: Row(children: [
                      _hint('↑↓', s.ar ? 'تنقّل' : 'navigate'),
                      const SizedBox(width: 16),
                      _hint('↵', s.ar ? 'فتح' : 'open'),
                      const SizedBox(width: 16),
                      _hint('esc', s.ar ? 'إغلاق' : 'close'),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _hint(String key, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5),
            color: kFg.withValues(alpha: 0.08),
          ),
          child: Text(key, style: TextStyle(color: kMuted, fontSize: 11, fontWeight: FontWeight.w700)),
        ),
        const SizedBox(width: 6),
        Text(label, style: TextStyle(color: kMuted, fontSize: 12)),
      ]);

  Widget _row(S s, _Entry entry, bool selected, VoidCallback onHover) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    Widget leading;
    Widget title;
    Widget? subtitle;
    Widget? trailing;
    switch (entry.kind) {
      case _EntryKind.item:
        final item = entry.item!;
        leading = ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 40,
            height: 40,
            child: NetImage(item.image,
                decodeWidth: 96,
                fit: item.kind == MediaKind.live ? BoxFit.contain : BoxFit.cover,
                fallbackText: item.title),
          ),
        );
        title = BidiText(item.title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600));
        final meta = [
          if (item.kind == MediaKind.live && item.channelNum != null) '#${item.channelNum}',
          if (item.year != null) item.year!,
          if (item.hasRating) '★ ${item.rating.toStringAsFixed(1)}',
          if (item.genre != null && item.genre!.isNotEmpty) item.genre!,
        ].join('  ·  ');
        subtitle = meta.isEmpty
            ? null
            : Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: kMuted, fontSize: 12.5));
        trailing = Icon(
          macIcon(item.kind == MediaKind.live ? Icons.play_arrow_rounded : Icons.info_outline_rounded),
          size: 20,
          color: selected ? kAccent : kMuted,
        );
      case _EntryKind.action:
        final def = _actions.firstWhere((a) => a.action == entry.action);
        leading = Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: kAccent.withValues(alpha: selected ? 0.22 : 0.12),
          ),
          child: Icon(macIcon(def.icon), size: 21, color: kAccent),
        );
        title = Text(s.ar ? def.ar : def.en,
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600));
      case _EntryKind.recent:
        leading = SizedBox(
          width: 40,
          height: 40,
          child: Icon(macIcon(Icons.history_rounded), size: 21, color: kMuted),
        );
        title = Text(entry.recent!, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600));
      case _EntryKind.seeAll:
        leading = SizedBox(
          width: 40,
          height: 40,
          child: Icon(macIcon(Icons.manage_search_rounded), size: 22, color: kMuted),
        );
        title = Text(
          s.ar ? 'كل النتايج لـ "$_query"' : 'See all results for "$_query"',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
        );
        trailing = Icon(rtl ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
            size: 20, color: kMuted);
      case _EntryKind.header || _EntryKind.message:
        leading = const SizedBox.shrink();
        title = const SizedBox.shrink();
    }
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _activate(entry),
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: selected ? kAccent.withValues(alpha: 0.14) : Colors.transparent,
          ),
          child: Row(children: [
            leading,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  title,
                  if (subtitle != null) ...[const SizedBox(height: 2), subtitle],
                ],
              ),
            ),
            if (trailing != null) ...[const SizedBox(width: 8), trailing],
          ]),
        ),
      ),
    );
  }
}
