import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/layout.dart';
import 'core/strings.dart';
import 'core/theme.dart';
import 'data/models.dart';
import 'state/app_state.dart';
import 'ui/launcher.dart';
import 'ui/screens/browse.dart';
import 'ui/widgets/app_background.dart';
import 'ui/screens/home.dart';
import 'ui/screens/live.dart';
import 'ui/screens/login.dart';
import 'ui/screens/matches.dart';
import 'ui/screens/search.dart';
import 'ui/screens/settings.dart';

class SahraApp extends StatelessWidget {
  SahraApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => MaterialApp(
        title: 'Sahra',
        navigatorKey: app.navigatorKey,
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        scrollBehavior: const _AppScrollBehavior(),
        locale: app.locale,
        supportedLocales: [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: KeyedSubtree(
          key: ValueKey('${Palette.current.id}-${app.account != null}'),
          child: app.account == null ? LoginScreen() : Shell(),
        ),
      ),
    );
  }
}

enum _Tab { home, series, movies, matches, live, search, settings }

class Shell extends StatefulWidget {
  Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  _Tab _tab = _Tab.home;
  bool _scrolled = false;
  final _searchKey = GlobalKey<SearchScreenState>();
  late final Map<_Tab, Widget> _pages = {
    _Tab.home: const HomeScreen(),
    _Tab.series: BrowseScreen(kind: MediaKind.series),
    _Tab.movies: BrowseScreen(kind: MediaKind.movie),
    _Tab.matches: MatchesScreen(),
    _Tab.live: LiveScreen(),
    _Tab.search: SearchScreen(key: _searchKey),
    _Tab.settings: SettingsScreen(),
  };

  @override
  void initState() {
    super.initState();
    final app = AppState.instance;
    app.onOpenChannel = (id) {
      final m = app.catalog.item(MediaKind.live, id);
      final ctx = app.navigatorKey.currentContext;
      if (m != null && ctx != null) playLive(ctx, m);
    };
  }

  Widget _matchBanner() {
    final app = AppState.instance;
    return ValueListenableBuilder<(String, int)?>(
      valueListenable: app.matchBanner,
      builder: (context, b, _) {
        if (b == null) return const SizedBox.shrink();
        final s = S.of(context);
        return Positioned(
          top: kTopNavHeight + 10,
          left: 0,
          right: 0,
          child: Center(
            child: Material(
              color: kSurface2,
              elevation: 12,
              borderRadius: BorderRadius.circular(14),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 10, 10, 10),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Text('⚽', style: TextStyle(fontSize: 22)),
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: Text(b.$1, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                  ),
                  const SizedBox(width: 14),
                  FilledButton(
                    onPressed: () {
                      app.matchBanner.value = null;
                      app.onOpenChannel?.call(b.$2);
                    },
                    child: Text(s.play),
                  ),
                  IconButton(
                    onPressed: () => app.matchBanner.value = null,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }

  void _select(_Tab t) {
    setState(() {
      _tab = t;
      _scrolled = false;
    });
    if (t == _Tab.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchKey.currentState?.focus());
    }
  }

  (IconData, IconData, String) _meta(_Tab t, S s) => switch (t) {
        _Tab.home => (Icons.home_outlined, Icons.home_rounded, s.home),
        _Tab.series => (Icons.video_library_outlined, Icons.video_library_rounded, s.series),
        _Tab.movies => (Icons.movie_outlined, Icons.movie_rounded, s.movies),
        _Tab.matches => (Icons.sports_soccer_outlined, Icons.sports_soccer_rounded, s.matches),
        _Tab.live => (Icons.live_tv_outlined, Icons.live_tv_rounded, s.live),
        _Tab.search => (Icons.search_rounded, Icons.search_rounded, s.search),
        _Tab.settings => (Icons.person_outline_rounded, Icons.person_rounded, s.settings),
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
    final pages = IndexedStack(
      index: _Tab.values.indexOf(_tab),
      children: [for (final t in _Tab.values) _pages[t]!],
    );

    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyK, control: true): () => _select(_Tab.search),
        SingleActivator(LogicalKeyboardKey.keyK, meta: true): () => _select(_Tab.search),
        SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _select(_Tab.search),
        SingleActivator(LogicalKeyboardKey.keyF, meta: true): () => _select(_Tab.search),
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, c) {
          if (c.maxWidth < 760) {
            final tabs = [_Tab.home, _Tab.series, _Tab.movies, _Tab.matches, _Tab.live, _Tab.search];
            return Scaffold(
              body: SafeArea(
                bottom: false,
                child: TopInset(value: 12, child: pages),
              ),
              bottomNavigationBar: NavigationBar(
                backgroundColor: kSurface,
                indicatorColor: kAccent.withValues(alpha: 0.18),
                selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : 0,
                onDestinationSelected: (i) => _select(tabs[i]),
                destinations: [
                  for (final t in tabs)
                    NavigationDestination(
                      icon: Icon(_meta(t, s).$1),
                      selectedIcon: Icon(_meta(t, s).$2, color: kAccent),
                      label: _meta(t, s).$3,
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
                  child: TopInset(value: kTopNavHeight + 8, child: pages),
                ),
                _matchBanner(),
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  child: _TopNav(
                    selected: _tab,
                    solid: _scrolled,
                    onSelect: _select,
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
  final String Function(_Tab) label;

  const _TopNav({
    required this.selected,
    required this.solid,
    required this.onSelect,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      height: kTopNavHeight,
      padding: const EdgeInsets.symmetric(horizontal: 28),
      decoration: BoxDecoration(
        color: solid ? kBg.withValues(alpha: 0.96) : null,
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
          InkWell(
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
                const SizedBox(width: 10),
                Text(s.appName, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Colors.white)),
              ]),
            ),
          ),
          // ---- sections: text links with a glowing indicator (TV / Netflix style)
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  for (final t in [_Tab.home, _Tab.series, _Tab.movies, _Tab.matches, _Tab.live])
                    _NavLink(text: label(t), active: t == selected, onTap: () => onSelect(t)),
                ]),
              ),
            ),
          ),
          const _SyncDot(),
          _RoundAction(
            icon: Icons.search_rounded,
            tooltip: '${s.search}  (Ctrl K)',
            active: selected == _Tab.search,
            onTap: () => onSelect(_Tab.search),
          ),
          const SizedBox(width: 10),
          _RoundAction(
            icon: Icons.tune_rounded,
            tooltip: s.settings,
            active: selected == _Tab.settings,
            onTap: () => onSelect(_Tab.settings),
          ),
        ],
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
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: active ? kAccent : Colors.white.withValues(alpha: 0.08),
            border: Border.all(color: active ? kAccent : Colors.white.withValues(alpha: 0.14)),
          ),
          child: Icon(icon, size: 22, color: active ? kOnAccent : Colors.white),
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
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            AnimatedDefaultTextStyle(
              duration: const Duration(milliseconds: 160),
              style: TextStyle(
                fontFamily: DefaultTextStyle.of(context).style.fontFamily,
                fontSize: 16,
                fontWeight: a ? FontWeight.w800 : FontWeight.w600,
                color: lit ? Colors.white : const Color(0x99FFFFFF),
              ),
              child: Text(widget.text),
            ),
            const SizedBox(height: 6),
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
