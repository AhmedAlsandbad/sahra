import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';

/// "Manage content": per playlist, reorder, hide/show and rename the
/// Live / Movies / Series categories. Stored in the playlist's database
/// (order and names in CatalogRepo, visibility in the existing hidden
/// sections), so every screen picks it up.
class ManageContentScreen extends StatefulWidget {
  const ManageContentScreen({super.key});

  @override
  State<ManageContentScreen> createState() => _ManageContentScreenState();
}

class _ManageContentScreenState extends State<ManageContentScreen> {
  final app = AppState.instance;

  void _changed() {
    app.layoutTick.value++;
    setState(() {});
  }

  Future<void> _rename(MediaKind kind, Category c) async {
    final s = S.of(context);
    final ctrl = TextEditingController(text: c.title);
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(s.ar ? 'تغيير اسم القسم' : 'Rename category'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(c.name, style: TypeScale.caption.copyWith(color: kMuted)),
          const SizedBox(height: Space.s),
          TextField(controller: ctrl, autofocus: true, onSubmitted: (t) => Navigator.pop(d, t)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, ''), child: Text(s.ar ? 'الاسم الأصلي' : 'Reset')),
          TextButton(onPressed: () => Navigator.pop(d), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(d, ctrl.text), child: Text(s.ar ? 'حفظ' : 'Save')),
        ],
      ),
    );
    ctrl.dispose();
    if (v == null) return;
    app.catalog.renameCategory(kind, c.id, v);
    _changed();
  }

  Widget _list(MediaKind kind) {
    final s = S.of(context);
    final cats = app.catalog.categories(kind);
    final hidden = app.prefs.hiddenSections;
    if (cats.isEmpty) {
      return Center(child: Text(s.noResults, style: const TextStyle(color: kMuted)));
    }
    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(Space.l, Space.m, Space.l, Space.xxxl),
      buildDefaultDragHandles: false,
      itemCount: cats.length,
      onReorder: (from, to) {
        if (to > from) to -= 1;
        final ids = [for (final c in cats) c.id];
        ids.insert(to, ids.removeAt(from));
        app.catalog.setCategoryOrder(kind, ids);
        _changed();
      },
      itemBuilder: (context, i) {
        final c = cats[i];
        final key = '${kind.key}:${c.id}';
        final visible = !hidden.contains(key);
        return Card(
          key: ValueKey(key),
          margin: const EdgeInsets.symmetric(vertical: 3),
          child: ListTile(
            leading: ReorderableDragStartListener(
              index: i,
              child: const Icon(Icons.drag_indicator_rounded, color: kMuted),
            ),
            title: Opacity(
              opacity: visible ? 1 : 0.45,
              child: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
            subtitle: c.customName != null || c.title != c.name
                ? Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TypeScale.caption.copyWith(color: kMuted))
                : null,
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(
                tooltip: s.ar ? 'تغيير الاسم' : 'Rename',
                icon: const Icon(Icons.edit_outlined),
                onPressed: () => _rename(kind, c),
              ),
              Switch(
                value: visible,
                onChanged: (v) {
                  app.prefs.setHidden(kind.key, c.id, !v);
                  _changed();
                },
              ),
            ]),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: kBg,
          title: Text(s.ar ? 'ترتيب المحتوى' : 'Manage content'),
          actions: [
            TextButton(
              onPressed: () {
                for (final k in MediaKind.values) {
                  app.catalog.setCategoryOrder(k, const []);
                }
                _changed();
              },
              child: Text(s.ar ? 'الترتيب الأصلي' : 'Reset order'),
            ),
          ],
          bottom: TabBar(
            indicatorColor: kAccent,
            labelColor: kText,
            tabs: [Tab(text: s.live), Tab(text: s.movies), Tab(text: s.series)],
          ),
        ),
        body: TabBarView(children: [
          _list(MediaKind.live),
          _list(MediaKind.movie),
          _list(MediaKind.series),
        ]),
      ),
    );
  }
}
