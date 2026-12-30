import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:window_manager/window_manager.dart';

import 'core/layout.dart';
import 'core/strings.dart';
import 'core/theme.dart';
import 'data/models.dart';
import 'platform/mac_bridge.dart';
import 'state/app_state.dart';
import 'ui/launcher.dart';
import 'ui/screens/browse.dart';
import 'ui/screens/customize_home.dart';
import 'ui/screens/guide.dart';
import 'ui/widgets/app_background.dart';
import 'ui/widgets/command_palette.dart';
import 'ui/widgets/mac_title_bar.dart';
import 'ui/screens/home.dart';
import 'ui/screens/live.dart';
import 'ui/screens/login.dart';
import 'ui/screens/search.dart';
import 'ui/screens/settings.dart';
import 'ui/widgets/account_switcher.dart';
import 'ui/widgets/focus_ring.dart';
import 'ui/widgets/mac_icons.dart';
import 'ui/widgets/shortcuts_sheet.dart';

class SahraApp extends StatefulWidget {
  /// Section to open first ('home', 'series', 'movies', 'live', 'search',
  /// 'settings'); used by the screenshot tests.
  final String? initialTab;
  SahraApp({super.key, this.initialTab});

  @override
  State<SahraApp> createState() => _SahraAppState();
}

class _SahraAppState extends State<SahraApp> {
  bool get _isMac => !kIsWeb && Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    if (_isMac) {
      // Title-bar colour follows the palette. A listener, not build():
      // build must stay side-effect free, and MacBridge already dedupes
      // unchanged colours, so firing on every notification is cheap.
      AppState.instance.addListener(_applyWindowChrome);
      WidgetsBinding.instance.addPostFrameCallback((_) => _applyWindowChrome());
    }
  }

  void _applyWindowChrome() => unawaited(MacBridge.applyWindowChrome(kBg));

  @override
  void dispose() {
    if (_isMac) AppState.instance.removeListener(_applyWindowChrome);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final materialApp = ListenableBuilder(
      listenable: app,
      builder: (context, _) => MaterialApp(
        title: 'Sahra',
        navigatorKey: app.navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        scrollBehavior: const _AppScrollBehavior(),
        builder: (context, child) => MacTitleBarFrame(child: child ?? const SizedBox.shrink()),
        locale: app.locale,
        supportedLocales: [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        // Keyed by account only: a theme change rebuilds in place (every
        // palette colour is read in build via kBg/kAccent/...), so scroll
        // position, selected tab and search state survive it. Including the
        // palette id here used to destroy the whole Shell on every toggle.
        home: KeyedSubtree(
          key: ValueKey(app.activeAccount?.id),
          child: app.activeAccount == null ? LoginScreen() : Shell(initialTab: widget.initialTab),
        ),
      ),
    );
    if (!_isMac) return materialApp;
    // Rebuilt on language change only, so the menu titles follow the app
    // language without rebuilding on account/theme notifications.
    return ValueListenableBuilder<Locale>(
      valueListenable: app.localeListenable,
      builder: (_, __, child) => MacMenuBar(child: child!),
      child: materialApp,
    );
  }
}

/// Native macOS menu bar: app menu (About, Settings ⌘,, Hide, Quit ⌘Q),
/// Playback, View (Full Screen ⌃⌘F) and Window menus.
class MacMenuBar extends StatelessWidget {
  final Widget child;
  const MacMenuBar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    final ar = app.locale.languageCode == 'ar';
    void send(AppCommand c) => app.commands.add(c);
    PlatformMenuItem provided(PlatformProvidedMenuItemType t) => PlatformProvidedMenuItem(type: t);
    bool has(PlatformProvidedMenuItemType t) => PlatformProvidedMenuItem.hasMenu(t);
    return PlatformMenuBar(
      menus: [
        PlatformMenu(label: 'Sahra', menus: [
          PlatformMenuItemGroup(members: [
            if (has(PlatformProvidedMenuItemType.about)) provided(PlatformProvidedMenuItemType.about),
          ]),
          PlatformMenuItemGroup(members: [
            PlatformMenuItem(
              label: ar ? 'الإعدادات…' : 'Settings…',
              shortcut: const SingleActivator(LogicalKeyboardKey.comma, meta: true),
              onSelected: () => send(AppCommand.settings),
            ),
          ]),
          PlatformMenuItemGroup(members: [
            for (final t in [
              PlatformProvidedMenuItemType.hide,
              PlatformProvidedMenuItemType.hideOtherApplications,
              PlatformProvidedMenuItemType.showAllApplications,
            ])
              if (has(t)) provided(t),
          ]),
          PlatformMenuItemGroup(members: [
            if (has(PlatformProvidedMenuItemType.quit)) provided(PlatformProvidedMenuItemType.quit),
          ]),
        ]),
        PlatformMenu(label: ar ? 'تشغيل' : 'Playback', menus: [
          PlatformMenuItemGroup(members: [
            // Space is handled by the player itself: a Space key equivalent
            // here would swallow spaces typed into search fields.
            PlatformMenuItem(label: ar ? 'تشغيل / إيقاف مؤقت (مسافة)' : 'Play / Pause (Space)', onSelected: () => send(AppCommand.playPause)),
            PlatformMenuItem(
              label: ar ? 'القناة التالية' : 'Next Channel',
              shortcut: const SingleActivator(LogicalKeyboardKey.arrowDown, meta: true),
              onSelected: () => send(AppCommand.nextChannel),
            ),
            PlatformMenuItem(
              label: ar ? 'القناة السابقة' : 'Previous Channel',
              shortcut: const SingleActivator(LogicalKeyboardKey.arrowUp, meta: true),
              onSelected: () => send(AppCommand.previousChannel),
            ),
          ]),
          PlatformMenuItemGroup(members: [
            PlatformMenuItem(
              label: ar ? 'بحث' : 'Search',
              shortcut: const SingleActivator(LogicalKeyboardKey.keyK, meta: true),
              onSelected: () => send(AppCommand.search),
            ),
          ]),
        ]),
        PlatformMenu(label: ar ? 'انتقال' : 'Go', menus: [
          for (final (i, cmd, en, arLabel) in [
            (1, AppCommand.goHome, 'Home', 'الرئيسية'),
            (2, AppCommand.goSeries, 'Series', 'المسلسلات'),
            (3, AppCommand.goMovies, 'Movies', 'الأفلام'),
            (4, AppCommand.goLive, 'Live TV', 'البث المباشر'),
          ])
            PlatformMenuItem(
              label: ar ? arLabel : en,
              shortcut: SingleActivator(_digitKeys[i - 1], meta: true),
              onSelected: () => send(cmd),
            ),
        ]),
        PlatformMenu(label: ar ? 'عرض' : 'View', menus: [
          PlatformMenuItem(
            label: ar ? 'ملء الشاشة' : 'Toggle Full Screen',
            shortcut: const SingleActivator(LogicalKeyboardKey.keyF, meta: true, control: true),
            onSelected: () => send(AppCommand.fullscreen),
          ),
        ]),
        PlatformMenu(label: ar ? 'نافذة' : 'Window', menus: [
          PlatformMenuItemGroup(members: [
            for (final t in [PlatformProvidedMenuItemType.minimizeWindow, PlatformProvidedMenuItemType.zoomWindow])
              if (has(t)) provided(t),
          ]),
          PlatformMenuItemGroup(members: [
            if (has(PlatformProvidedMenuItemType.arrangeWindowsInFront))
              provided(PlatformProvidedMenuItemType.arrangeWindowsInFront),
          ]),
        ]),
        PlatformMenu(label: ar ? 'مساعدة' : 'Help', menus: [
          PlatformMenuItem(
            label: ar ? 'اختصارات الكيبورد' : 'Keyboard Shortcuts',
            shortcut: const SingleActivator(LogicalKeyboardKey.slash, meta: true),
            onSelected: () => send(AppCommand.shortcuts),
          ),
        ]),
      ],
      child: child,
    );
  }
}

const _digitKeys = [
  LogicalKeyboardKey.digit1,
  LogicalKeyboardKey.digit2,
  LogicalKeyboardKey.digit3,
  LogicalKeyboardKey.digit4,
];

enum _Tab { home, series, movies, live, search, settings }

class Shell extends StatefulWidget {
  final String? initialTab;
  Shell({super.key, this.initialTab});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  late _Tab _tab = _Tab.values.firstWhere((t) => t.name == widget.initialTab, orElse: () => _Tab.home);
  late final Set<_Tab> _visited = {_tab};
  bool _scrolled = false;
  StreamSubscription<AppCommand>? _commands;

  @override
  void initState() {
    super.initState();
    _commands = AppState.instance.commands.stream.listen((c) {
      if (!mounted) return;
      switch (c) {
        case AppCommand.settings:
          _select(_Tab.settings);
        case AppCommand.search:
          _openPalette();
        case AppCommand.fullscreen:
          // The player handles its own full screen while it is open.
          if (!AppState.instance.isPlaying) unawaited(_toggleWindowFullScreen());
        case AppCommand.goHome:
          _go(_Tab.home);
        case AppCommand.goSeries:
          _go(_Tab.series);
        case AppCommand.goMovies:
          _go(_Tab.movies);
        case AppCommand.goLive:
          _go(_Tab.live);
        case AppCommand.shortcuts:
          unawaited(showShortcutsSheet(context));
        default:
          break;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(maybeShowFirstRunTips(context));
    });
  }

  /// Go menu (⌘1–⌘4): back to the top level, then open the section.
  /// Ignored while a video plays so a stray shortcut never closes it.
  void _go(_Tab t) {
    final app = AppState.instance;
    if (app.isPlaying) return;
    app.navigatorKey.currentState?.popUntil((r) => r.isFirst);
    _select(t);
  }

  Future<void> _toggleWindowFullScreen() async {
    try {
      await windowManager.setFullScreen(!await windowManager.isFullScreen());
    } catch (_) {}
  }

  @override
  void dispose() {
    _commands?.cancel();
    super.dispose();
  }
  final _searchKey = GlobalKey<SearchScreenState>();
  late final Map<_Tab, Widget> _pages = {
    _Tab.home: const HomeScreen(),
    _Tab.series: BrowseScreen(kind: MediaKind.series),
    _Tab.movies: BrowseScreen(kind: MediaKind.movie),
    _Tab.live: LiveScreen(),
    _Tab.search: SearchScreen(key: _searchKey),
    _Tab.settings: SettingsScreen(),
  };

  void _select(_Tab t) {
    setState(() {
      _tab = t;
      _visited.add(t);
      _scrolled = false;
    });
    if (t == _Tab.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchKey.currentState?.focus());
    }
  }

  bool _paletteOpen = false;

  /// ⌘K / Ctrl+K: command palette overlay over the current screen. The
  /// Search tab remains the full-results surface (Ctrl/⌘+F, bottom nav,
  /// and the palette's "See all results" land there).
  void _openPalette() {
    final app = AppState.instance;
    // Never cover the player; it has its own channel/episode drawers.
    if (_paletteOpen || app.isPlaying || app.activeAccount == null) return;
    _paletteOpen = true;
    unawaited(showCommandPalette(
      context,
      onOpenItem: (item, query) {
        if (query.trim().isNotEmpty) app.prefs.addRecentSearch(query);
        openItem(context, item);
      },
      onSeeAll: (query) {
        _select(_Tab.search);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _searchKey.currentState?.showQuery(query);
        });
      },
      onAction: _paletteAction,
    ).whenComplete(() => _paletteOpen = false));
  }

  void _paletteAction(PaletteAction action) {
    final app = AppState.instance;
    final s = S.of(context);
    switch (action) {
      case PaletteAction.home:
        _go(_Tab.home);
      case PaletteAction.live:
        _go(_Tab.live);
      case PaletteAction.movies:
        _go(_Tab.movies);
      case PaletteAction.series:
        _go(_Tab.series);
      case PaletteAction.settings:
        _go(_Tab.settings);
      case PaletteAction.guide:
        final channels = app.catalog.livePage(limit: 200);
        if (channels.isEmpty) {
          _go(_Tab.live);
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => GuideScreen(
              title: s.ar ? 'دليل البرامج' : 'TV guide',
              channels: channels,
            ),
          ));
        }
      case PaletteAction.customizeHome:
        Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => const CustomizeHomeScreen()),
        );
      case PaletteAction.refreshLibrary:
        unawaited(app.refreshCatalog());
    }
  }

  (IconData, IconData, String) _meta(_Tab t, S s) => switch (t) {
        _Tab.home => (Icons.home_outlined, Icons.home_rounded, s.home),
        _Tab.series => (Icons.video_library_outlined, Icons.video_library_rounded, s.series),
        _Tab.movies => (Icons.movie_outlined, Icons.movie_rounded, s.movies),
        _Tab.live => (Icons.live_tv_outlined, Icons.live_tv_rounded, s.live),
        _Tab.search => (Icons.search_rounded, Icons.search_rounded, s.search),
        _Tab.settings => (Icons.settings_outlined, Icons.settings_rounded, s.settings),
      };

  bool _onScroll(ScrollUpdateNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    final scrolled = n.metrics.pixels > 24;
    if (scrolled != _scrolled) setState(() => _scrolled = scrolled);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // Build each tab on first visit only, at every width: eagerly building
    // all six ran Home's row queries, both Browse reloads, Live's reload,
    // Search and Settings before the first frame on desktop. Once visited a
    // tab stays in the stack (state retained), but TickerMode stops its
    // animations — and ticker-gated timers like the home hero carousel —
    // while it is offscreen.
    final pages = IndexedStack(
      index: _Tab.values.indexOf(_tab),
      children: [for (final t in _Tab.values)
        if (_visited.contains(t))
          TickerMode(enabled: t == _tab, child: _pages[t]!)
        else
          const SizedBox.shrink()],
    );

    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyK, control: true): _openPalette,
        SingleActivator(LogicalKeyboardKey.keyK, meta: true): _openPalette,
        SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _select(_Tab.search),
        SingleActivator(LogicalKeyboardKey.keyF, meta: true): () => _select(_Tab.search),
        SingleActivator(LogicalKeyboardKey.slash, control: true): () => unawaited(showShortcutsSheet(context)),
        for (final (i, t) in [(0, _Tab.home), (1, _Tab.series), (2, _Tab.movies), (3, _Tab.live)])
          SingleActivator(_digitKeys[i], control: true): () => _go(t),
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, c) {
          if (c.maxWidth < 760) {
            final tabs = [_Tab.home, _Tab.live, _Tab.search];
            return Scaffold(
              body: SafeArea(
                bottom: false,
                child: TopInset(value: 12, child: pages),
              ),
              bottomNavigationBar: NavigationBar(
                height: 68,
                labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
                backgroundColor: kSurface,
                indicatorColor: kAccent.withValues(alpha: 0.18),
                selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : tabs.length,
                onDestinationSelected: (i) {
                  if (i < tabs.length) {
                    _select(tabs[i]);
                  } else {
                    showModalBottomSheet<void>(
                      context: context,
                      showDragHandle: true,
                      builder: (sheetContext) => SafeArea(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                            child: Align(alignment: AlignmentDirectional.centerStart,
                              child: Text(s.ar ? 'استكشف سهرة' : 'Explore Sahra',
                                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700))),
                          ),
                          for (final t in [_Tab.series, _Tab.movies, _Tab.settings])
                            ListTile(
                              leading: Icon(macIcon(_meta(t, s).$1)),
                              title: Text(_meta(t, s).$3),
                              onTap: () { Navigator.pop(sheetContext); _select(t); },
                            ),
                          if (AppState.instance.activeAccount case final active?)
                            ListTile(
                              leading: AccountAvatar(info: active, size: 28, active: true),
                              title: Text(s.ar ? 'تبديل القائمة' : 'Switch playlist'),
                              subtitle: Text(active.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                              onTap: () {
                                Navigator.pop(sheetContext);
                                showAccountSwitcher(context);
                              },
                            ),
                        ]),
                      ),
                    );
                  }
                },
                destinations: [
                  for (final t in tabs)
                    NavigationDestination(
                      icon: Icon(macIcon(_meta(t, s).$1)),
                      selectedIcon: Icon(macIcon(_meta(t, s).$2), color: kAccent),
                      label: _meta(t, s).$3,
                    ),
                  NavigationDestination(
                    icon: Icon(macIcon(Icons.more_horiz_rounded)),
                    label: s.ar ? 'المزيد' : 'More',
                  ),
                ],
              ),
            );
          }
          return Scaffold(
            backgroundColor: kBg,
            body: AppBackground(child: Stack(
              children: [
                NotificationListener<ScrollUpdateNotification>(
                  onNotification: _onScroll,
                  child: TopInset(value: kTopNavHeight + 8 + MediaQuery.paddingOf(context).top, child: pages),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: _TopNav(
                    selected: _tab,
                    solid: _scrolled,
                    onSelect: _select,
                    onSearch: _openPalette,
                    label: (t) => _meta(t, s).$3,
                  ),
                ),
              ],
            )),
          );
        }),
      ),
    );
  }
}

/// Floating top bar: logo, a pill group of sections, and a search pill.
/// Transparent over the billboard, solid once the page scrolls.
class _TopNav extends StatelessWidget {
  final _Tab selected;
  final bool solid;
  final ValueChanged<_Tab> onSelect;
  final VoidCallback onSearch;
  final String Function(_Tab) label;

  const _TopNav({
    required this.selected,
    required this.solid,
    required this.onSelect,
    required this.onSearch,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    // macOS: the bar sits below the see-through title bar and its traffic lights.
    final titleBar = MediaQuery.paddingOf(context).top;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      height: kTopNavHeight + titleBar,
      padding: EdgeInsets.only(left: Space.s300, right: Space.s300, top: titleBar),
      decoration: BoxDecoration(
        // Fully opaque once scrolled, so nothing ghosts through the bar.
        color: solid ? kBg : null,
        gradient: solid
            ? null
            : LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [kBg.withValues(alpha: 0.9), kBg.withValues(alpha: 0)],
              ),
        border: Border(bottom: BorderSide(color: solid ? kStroke : Colors.transparent)),
      ),
      child: Row(
        children: [
          // ---- logo
          FocusRing(
            child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => onSelect(_Tab.home),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    gradient: LinearGradient(colors: [kAccent, Color.lerp(kAccent, Palette.current.glow, 0.55)!]),
                  ),
                  child: Palette.current.id == 'red'
                      ? Padding(
                          padding: const EdgeInsets.all(3),
                          child: Image.asset('assets/al_ahly.png', fit: BoxFit.contain, cacheWidth: 96),
                        )
                      : ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Image.asset('assets/sahra_brand.png', fit: BoxFit.cover, cacheWidth: 96),
                        ),
                ),
                const SizedBox(width: Space.s100),
                Text(s.appName, style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: kText)),
              ]),
            ),
            ),
          ),
          // ---- sections: text links with a glowing indicator (TV / Netflix style)
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final t in [_Tab.home, _Tab.series, _Tab.movies, _Tab.live])
                    _NavLink(text: label(t), active: t == selected, onTap: () => onSelect(t)),
                ]),
              ),
            ),
          ),
          const _SyncDot(),
          _SearchPill(
            label: s.ar ? 'ابحث…' : 'Search',
            active: selected == _Tab.search,
            onTap: onSearch,
          ),
          const SizedBox(width: Space.s100),
          if (AppState.instance.activeAccount case final active?) ...[
            Tooltip(
              message: '${s.ar ? 'القائمة' : 'Playlist'}: ${active.name}',
              child: FocusRing(
                borderRadius: const BorderRadius.all(Radius.circular(22)),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => showAccountSwitcher(context),
                  child: AccountAvatar(info: active, size: TouchTarget.min),
                ),
              ),
            ),
            const SizedBox(width: 10),
          ],
          _RoundAction(
            icon: Icons.settings_outlined,
            tooltip: s.settings,
            active: selected == _Tab.settings,
            onTap: () => onSelect(_Tab.settings),
          ),
        ],
      ),
    );
  }
}

/// Labeled search entry in the top bar (Netflix/UHF style): icon, "Search…"
/// and the ⌘K / Ctrl K hint on roomy windows.
class _SearchPill extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const _SearchPill({required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final showHint = MediaQuery.sizeOf(context).width >= 1000;
    final hint = (!kIsWeb && Platform.isMacOS) ? '⌘K' : 'Ctrl K';
    final fg = active ? kOnAccent : kText;
    return Tooltip(
      message: '$label  ($hint)',
      child: FocusRing(
        borderRadius: const BorderRadius.all(Radius.circular(22)),
        child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          height: TouchTarget.min,
          padding: const EdgeInsets.symmetric(horizontal: Space.s150),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(22),
            color: active ? kAccent : kFg.withValues(alpha: 0.08),
            border: Border.all(color: active ? kAccent : kFg.withValues(alpha: 0.14)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(macIcon(Icons.search_rounded), size: 20, color: fg),
            const SizedBox(width: 8),
            Text(label, style: TextStyle(color: fg, fontWeight: FontWeight.w600, fontSize: 14)),
            if (showHint) ...[
              const SizedBox(width: Space.s100),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  color: kFg.withValues(alpha: active ? 0.18 : 0.10),
                ),
                child: Text(hint,
                    style: TextStyle(color: fg.withValues(alpha: 0.75), fontSize: 11.5, fontWeight: FontWeight.w600)),
              ),
            ],
          ]),
        ),
        ),
      ),
    );
  }
}

class _RoundAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  const _RoundAction({required this.icon, required this.tooltip, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: FocusRing(
        borderRadius: const BorderRadius.all(Radius.circular(22)),
        child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: TouchTarget.min,
          height: TouchTarget.min,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? kAccent : kFg.withValues(alpha: 0.08),
            border: Border.all(color: active ? kAccent : kFg.withValues(alpha: 0.14)),
          ),
          child: Icon(macIcon(icon), size: 22, color: active ? kOnAccent : kText),
        ),
        ),
      ),
    );
  }
}

class _NavLink extends StatefulWidget {
  final String text;
  final bool active;
  final VoidCallback onTap;
  const _NavLink({required this.text, required this.active, required this.onTap});

  @override
  State<_NavLink> createState() => _NavLinkState();
}

class _NavLinkState extends State<_NavLink> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final a = widget.active;
    final lit = a || _hover;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: FocusRing(
        borderRadius: const BorderRadius.all(Radius.circular(14)),
        child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          constraints: const BoxConstraints(minHeight: TouchTarget.min),
          padding: const EdgeInsets.fromLTRB(Space.s150, Space.s100, Space.s150, Space.s050),
          decoration: BoxDecoration(
            color: a ? kAccent.withValues(alpha: 0.12) : (_hover ? kFg.withValues(alpha: 0.05) : Colors.transparent),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 160),
              style: TextStyle(
                fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                fontSize: 16,
                fontWeight: a ? FontWeight.w700 : FontWeight.w600,
                color: lit ? kText : kMuted,
              ),
              child: Text(widget.text),
            ),
            const SizedBox(height: Space.s075),
            AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              height: 3,
              width: a ? 24 : (_hover ? 10 : 0),
              decoration: BoxDecoration(
                color: kAccent,
                borderRadius: BorderRadius.circular(2),
                boxShadow: a ? [BoxShadow(color: kAccent.withValues(alpha: 0.7), blurRadius: 10)] : null,
              ),
            ),
          ]),
        ),
        ),
      ),
    );
  }
}

class _SyncDot extends StatelessWidget {
  const _SyncDot();

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ValueListenableBuilder<SyncState>(
      valueListenable: AppState.instance.sync,
      builder: (context, st, _) {
        if (!st.running) return SizedBox.shrink();
        return Tooltip(
          message: s.syncing,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 10),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: kAccent),
            ),
          ),
        );
      },
    );
  }
}

/// Lets mouse / trackpad drag horizontal shelves, like touch.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}
