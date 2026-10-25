import 'dart:convert';

import '../core/db.dart';

/// Small JSON-backed user preferences (home layout, hidden sections, recents).
class Prefs {
  final Db db;
  Prefs(this.db);

  List<String> _list(String key) {
    final raw = db.getKv(key);
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).map((e) => '$e').toList();
    } catch (_) {
      return const [];
    }
  }

  void _setList(String key, List<String> v) => db.setKv(key, jsonEncode(v));

  // ---- recently watched live channels
  List<int> get recentLive => _list('recent_live').map(int.tryParse).whereType<int>().toList();

  void addRecentLive(int id) {
    final l = recentLive.where((x) => x != id).toList()..insert(0, id);
    _setList('recent_live', l.take(40).map((e) => '$e').toList());
  }

  // ---- hidden sections ("kind:categoryId")
  Set<String> get hiddenSections => _list('hidden_sections').toSet();

  bool isHidden(String kind, String catId) => hiddenSections.contains('$kind:$catId');

  void setHidden(String kind, String catId, bool hidden) {
    final s = hiddenSections;
    hidden ? s.add('$kind:$catId') : s.remove('$kind:$catId');
    _setList('hidden_sections', s.toList());
  }

  // ---- home rows (ordered ids); null = not customised yet
  List<String>? get homeRows => db.getKv('home_rows') == null ? null : _list('home_rows');
  set homeRows(List<String>? v) => v == null ? db.setKv('home_rows', null) : _setList('home_rows', v);
}
