import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/strings.dart';
import 'core/theme.dart';
import 'data/models.dart';
import 'state/app_state.dart';
import 'ui/screens/browse.dart';
import 'ui/screens/home.dart';
import 'ui/screens/login.dart';
import 'ui/screens/search.dart';
import 'ui/screens/settings.dart';

class SahraApp extends StatelessWidget {
  const SahraApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) => MaterialApp(
        title: 'Sahra',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        scrollBehavior: const _AppScrollBehavior(),
        locale: app.locale,
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: app.account == null ? const LoginScreen() : const Shell(),
      ),
    );
  }
}

enum _Tab { home, movies, series, live, search, settings }

class Shell extends StatefulWidget {
  const Shell({super.key});

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  _Tab _tab = _Tab.home;
  final _searchKey = GlobalKey<SearchScreenState>();
  late final Map<_Tab, Widget> _pages = {
    _Tab.home: const HomeScreen(),
    _Tab.movies: const BrowseScreen(kind: MediaKind.movie),
    _Tab.series: const BrowseScreen(kind: MediaKind.series),
    _Tab.live: const BrowseScreen(kind: MediaKind.live),
    _Tab.search: SearchScreen(key: _searchKey),
    _Tab.settings: const SettingsScreen(),
  };

  void _select(_Tab t) {
    setState(() => _tab = t);
    if (t == _Tab.search) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _searchKey.currentState?.focus());
    }
  }

  (IconData, IconData, String) _meta(_Tab t, S s) => switch (t) {
        _Tab.home => (Icons.home_outlined, Icons.home_rounded, s.home),
        _Tab.movies => (Icons.movie_outlined, Icons.movie_rounded, s.movies),
        _Tab.series => (Icons.video_library_outlined, Icons.video_library_rounded, s.series),
        _Tab.live => (Icons.live_tv_outlined, Icons.live_tv_rounded, s.live),
        _Tab.search => (Icons.search_rounded, Icons.search_rounded, s.search),
        _Tab.settings => (Icons.settings_outlined, Icons.settings_rounded, s.settings),
      };

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final body = IndexedStack(
      index: _Tab.values.indexOf(_tab),
      children: [for (final t in _Tab.values) _pages[t]!],
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () => _select(_Tab.search),
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true): () => _select(_Tab.search),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _select(_Tab.search),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () => _select(_Tab.search),
      },
      child: Focus(
        autofocus: true,
        child: LayoutBuilder(builder: (context, c) {
          if (c.maxWidth < 760) {
            final tabs = [_Tab.home, _Tab.movies, _Tab.series, _Tab.live, _Tab.search];
            return Scaffold(
              body: SafeArea(bottom: false, child: body),
              bottomNavigationBar: NavigationBar(
                backgroundColor: kSurface,
                selectedIndex: tabs.contains(_tab) ? tabs.indexOf(_tab) : 0,
                onDestinationSelected: (i) => _select(tabs[i]),
                destinations: [
                  for (final t in tabs)
                    NavigationDestination(
                      icon: Icon(_meta(t, s).$1),
                      selectedIcon: Icon(_meta(t, s).$2),
                      label: _meta(t, s).$3,
                    ),
                ],
              ),
            );
          }
          return Scaffold(
            body: Row(
              children: [
                _Sidebar(
                  selected: _tab,
                  onSelect: _select,
                  meta: (t) => _meta(t, s),
                ),
                const VerticalDivider(width: 1, thickness: 1, color: kStroke),
                Expanded(child: body),
              ],
            ),
          );
        }),
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  final _Tab selected;
  final ValueChanged<_Tab> onSelect;
  final (IconData, IconData, String) Function(_Tab) meta;

  const _Sidebar({required this.selected, required this.onSelect, required this.meta});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    Widget item(_Tab t) {
      final m = meta(t);
      final active = t == selected;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
        child: Material(
          color: active ? kAccent.withValues(alpha: 0.14) : Colors.transparent,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => onSelect(t),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(active ? m.$2 : m.$1, color: active ? kAccent : kMuted, size: 22),
                  const SizedBox(width: 14),
                  Text(m.$3,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                        color: active ? Colors.white : kMuted,
                      )),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      width: 232,
      color: kSurface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 28, 26, 22),
              child: Row(
                children: [
                  const Icon(Icons.nightlight_round, color: kAccent, size: 26),
                  const SizedBox(width: 10),
                  Text(s.appName,
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w900)),
                ],
              ),
            ),
            // Search pill: always one click away.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => onSelect(_Tab.search),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  decoration: BoxDecoration(
                    color: kSurface2,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: kStroke),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.search_rounded, color: kMuted, size: 20),
                      const SizedBox(width: 10),
                      Expanded(
                          child: Text(s.search,
                              style: const TextStyle(color: kMuted, fontSize: 14))),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: kStroke),
                        ),
                        child: const Text('⌘K',
                            style: TextStyle(color: kMuted, fontSize: 11)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            item(_Tab.home),
            item(_Tab.movies),
            item(_Tab.series),
            item(_Tab.live),
            const Spacer(),
            const _SyncIndicator(),
            item(_Tab.settings),
            const SizedBox(height: 14),
          ],
        ),
      ),
    );
  }
}

class _SyncIndicator extends StatelessWidget {
  const _SyncIndicator();

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return ValueListenableBuilder<SyncState>(
      valueListenable: AppState.instance.sync,
      builder: (context, st, _) {
        if (!st.running) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(26, 0, 26, 12),
          child: Row(
            children: [
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2, color: kAccent),
              ),
              const SizedBox(width: 10),
              Text(s.syncing, style: const TextStyle(color: kMuted, fontSize: 12.5)),
            ],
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
