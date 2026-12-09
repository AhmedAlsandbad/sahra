import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../../state/home_rows.dart';

/// Choose and order the rows on Home, and hide sections you never use.
class CustomizeHomeScreen extends StatefulWidget {
  const CustomizeHomeScreen({super.key});

  @override
  State<CustomizeHomeScreen> createState() => _CustomizeHomeScreenState();
}

class _CustomizeHomeScreenState extends State<CustomizeHomeScreen> {
  final app = AppState.instance;
  late List<String> _rows = List.of(HomeRows.current(app));
  late Set<String> _hidden = app.prefs.hiddenSections;
  String _filter = '';
  Timer? _filterTimer;
  // Category lists are queried once (and again when the catalogue
  // changes), not on every build / keystroke.
  Map<MediaKind, List<Category>> _cats = const {};
  Map<MediaKind, Map<String, Category>> _catById = const {};
  List<(MediaKind, Category)> _entries = const [];

  @override
  void initState() {
    super.initState();
    _loadCategories();
    app.catalogTick.addListener(_onCatalogChanged);
  }

  @override
  void dispose() {
    app.catalogTick.removeListener(_onCatalogChanged);
    _filterTimer?.cancel();
    super.dispose();
  }

  void _onCatalogChanged() {
    if (mounted) setState(_loadCategories);
  }

  void _loadCategories() {
    _cats = {
      for (final kind in [MediaKind.series, MediaKind.movie, MediaKind.live]) kind: app.catalog.categories(kind),
    };
    _catById = {
      for (final e in _cats.entries) e.key: {for (final c in e.value) c.id: c},
    };
    _applyFilter();
  }

  void _applyFilter() {
    final f = _filter.toLowerCase();
    _entries = [
      for (final kind in [MediaKind.series, MediaKind.movie, MediaKind.live])
        for (final c in _cats[kind] ?? const <Category>[])
          if (f.isEmpty || c.name.toLowerCase().contains(f)) (kind, c),
    ];
  }

  void _onFilter(String value) {
    _filterTimer?.cancel();
    _filterTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() {
        _filter = value;
        _applyFilter();
      });
    });
  }

  void _save() => HomeRows.save(app, _rows);

  /// Same text as [HomeRows.label], but resolves category rows from the
  /// cached lists instead of querying the catalogue once per row.
  String _label(S s, String id) {
    final c = HomeRows.parseCat(id);
    if (c == null) return HomeRows.label(app, s, id);
    final cat = _catById[c.$1]?[c.$2];
    final kindLabel = c.$1 == MediaKind.series ? s.series : s.movies;
    return cat == null ? id : '${cat.title} · $kindLabel';
  }

  List<String> _available() {
    final out = <String>[for (final b in HomeRows.builtIns) if (!_rows.contains(b)) b];
    for (final kind in [MediaKind.series, MediaKind.movie]) {
      for (final c in _cats[kind] ?? const <Category>[]) {
        final id = 'cat:${kind.key}:${c.id}';
        if (_rows.contains(id) || _hidden.contains('${kind.key}:${c.id}')) continue;
        out.add(id);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: kSurface,
          title: Text(s.customizeHome, style: const TextStyle(fontWeight: FontWeight.w800)),
          actions: [
            TextButton(
              onPressed: () => setState(() {
                _rows = HomeRows.defaults(app);
                _save();
              }),
              child: Text(s.resetDefault),
            ),
          ],
          bottom: TabBar(
            indicatorColor: kAccent,
            labelColor: Colors.white,
            tabs: [Tab(text: s.homeRowsTab), Tab(text: s.hiddenTab)],
          ),
        ),
        body: TabBarView(children: [_rowsTab(s), _hiddenTab(s)]),
      ),
    );
  }

  Widget _rowsTab(S s) {
    final avail = _available();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: ReorderableListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: _rows.length,
            onReorder: (a, b) => setState(() {
              if (b > a) b -= 1;
              _rows.insert(b, _rows.removeAt(a));
              _save();
            }),
            itemBuilder: (c, i) {
              final id = _rows[i];
              return Card(
                key: ValueKey(id),
                color: kSurface2,
                margin: const EdgeInsets.symmetric(vertical: 4),
                child: ListTile(
                  leading: const Icon(Icons.drag_indicator_rounded, color: kMuted),
                  title: Text(_label(s, id), maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                    onPressed: () => setState(() {
                      _rows.removeAt(i);
                      _save();
                    }),
                  ),
                ),
              );
            },
          ),
        ),
        VerticalDivider(width: 1, color: kStroke),
        SizedBox(
          width: 360,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(s.addRows, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
              const SizedBox(height: 10),
              for (final id in avail)
                ListTile(
                  dense: true,
                  title: Text(_label(s, id), maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Icon(Icons.add_circle_rounded, color: kAccent),
                  onTap: () => setState(() {
                    _rows.add(id);
                    _save();
                  }),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _hiddenTab(S s) {
    final entries = _entries;
    String kindLabel(MediaKind k) => switch (k) {
          MediaKind.series => s.series,
          MediaKind.movie => s.movies,
          MediaKind.live => s.live,
        };
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: TextField(
          onChanged: _onFilter,
          decoration: InputDecoration(
            hintText: s.filterCategories,
            prefixIcon: const Icon(Icons.search_rounded),
          ),
        ),
      ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          itemCount: entries.length,
          itemBuilder: (c, i) {
            final (kind, cat) = entries[i];
            final key = '${kind.key}:${cat.id}';
            final visible = !_hidden.contains(key);
            return SwitchListTile(
              dense: true,
              value: visible,
              activeColor: kAccent,
              title: Text(cat.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(kindLabel(kind), style: const TextStyle(color: kMuted, fontSize: 12)),
              onChanged: (v) => setState(() {
                app.prefs.setHidden(kind.key, cat.id, !v);
                _hidden = app.prefs.hiddenSections;
                if (!v) _rows.remove('cat:$key');
                HomeRows.save(app, _rows);
              }),
            );
          },
        ),
      ),
    ]);
  }
}
