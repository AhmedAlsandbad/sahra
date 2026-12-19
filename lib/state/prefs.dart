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

  // ---- recent searches (newest first, deduped case-insensitively)
  static const maxRecentSearches = 10;

  List<String> get recentSearches => _list('recent_searches');

  void addRecentSearch(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    final l = recentSearches.where((x) => x.toLowerCase() != q.toLowerCase()).toList()
      ..insert(0, q);
    _setList('recent_searches', l.take(maxRecentSearches).toList());
  }

  void clearRecentSearches() => db.setKv('recent_searches', null);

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

  /// Built-in home rows the user has already been offered. Rows added in a
  /// later version are slotted into a customised home once (see HomeRows).
  List<String>? get knownHomeRows => db.getKv('home_rows_known') == null ? null : _list('home_rows_known');
  set knownHomeRows(List<String>? v) => v == null ? db.setKv('home_rows_known', null) : _setList('home_rows_known', v);

  // ---- saved multiview setups (UHF-style), newest first
  static const maxSavedMultiviews = 8;

  List<SavedMultiview> get savedMultiviews {
    final raw = db.getKv('saved_multiviews');
    if (raw == null) return const [];
    try {
      return [
        for (final m in (jsonDecode(raw) as List).whereType<Map>())
          if (SavedMultiview.fromJson(Map<String, dynamic>.from(m)) case final v?) v,
      ];
    } catch (_) {
      return const [];
    }
  }

  set savedMultiviews(List<SavedMultiview> v) =>
      db.setKv('saved_multiviews', jsonEncode([for (final m in v.take(maxSavedMultiviews)) m.toJson()]));

  /// Saves [ids] under [name]; the same set of channels replaces its old entry.
  void saveMultiview(String name, List<int> ids, {String layout = SavedMultiview.defaultLayout}) {
    if (ids.isEmpty) return;
    final key = SavedMultiview.keyOf(ids);
    final list = savedMultiviews.where((m) => m.key != key).toList()
      ..insert(0, SavedMultiview(name.trim().isEmpty ? key : name.trim(), ids, layout: layout));
    savedMultiviews = list;
  }

  void removeMultiview(String key) => savedMultiviews = savedMultiviews.where((m) => m.key != key).toList();

  // ---- match reminders
  List<Map<String, dynamic>> get reminders {
    final raw = db.getKv('reminders');
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {
      return [];
    }
  }

  set reminders(List<Map<String, dynamic>> v) => db.setKv('reminders', jsonEncode(v));

  bool hasReminder(String key) => reminders.any((r) => r['key'] == key);

  Set<String> get reminderKeys => {for (final r in reminders) '${r['key']}'};

  void toggleReminder(String key, String title, DateTime start, int channelId, {String? channelTitle}) {
    final list = reminders;
    if (list.any((r) => r['key'] == key)) {
      list.removeWhere((r) => r['key'] == key);
    } else {
      list.add({
        'key': key,
        'title': title,
        'start': start.millisecondsSinceEpoch,
        'channel': channelId,
        if (channelTitle != null) 'channelTitle': channelTitle,
        'done': false,
      });
    }
    // Drop reminders older than a day.
    final cutoff = DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    list.removeWhere((r) => ((r['start'] as num?) ?? 0) < cutoff);
    reminders = list;
  }
}

/// A multiview layout the user saved: up to four live channel ids, in order,
/// plus the tile arrangement. Layouts saved before arrangements existed have
/// no 'layout' key and load as the 2x2 grid.
class SavedMultiview {
  final String name;
  final List<int> ids;
  final String layout;
  const SavedMultiview(this.name, this.ids, {this.layout = defaultLayout});

  static const defaultLayout = 'grid';
  static const layouts = {'grid', 'main_side', 'columns', 'focus_strip', 'side_by_side', 'three_up'};

  /// Identity of the layout (its channels in order), independent of the name.
  String get key => keyOf(ids);
  static String keyOf(List<int> ids) => ids.join(',');

  Map<String, dynamic> toJson() => {'name': name, 'ids': ids, 'layout': layout};

  static SavedMultiview? fromJson(Map<String, dynamic> j) {
    final ids = <int>[];
    for (final e in (j['ids'] as List?) ?? const []) {
      final v = e is int ? e : int.tryParse('$e');
      if (v != null) ids.add(v);
    }
    if (ids.isEmpty) return null;
    final layout = '${j['layout'] ?? defaultLayout}';
    return SavedMultiview('${j['name'] ?? ''}', ids.take(4).toList(),
        layout: layouts.contains(layout) ? layout : defaultLayout);
  }
}
