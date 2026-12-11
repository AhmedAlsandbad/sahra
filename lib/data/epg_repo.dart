import 'dart:async';
import 'dart:isolate';

import '../core/db.dart';
import '../core/normalize.dart';
import 'models.dart';
import 'xtream_api.dart';

class EpgProgram {
  final int streamId;
  final DateTime start;
  final DateTime end;
  final String title;
  final String? description;
  const EpgProgram(this.streamId, this.start, this.end, this.title, this.description);

  bool isLiveAt(DateTime t) => !t.isBefore(start) && t.isBefore(end);
}

/// Per-channel EPG cache in SQLite. Channels are fetched lazily (only the
/// ones you look at, or the sports channels for match detection) and kept
/// for a few hours, so the guide stays light.
class EpgRepo {
  final Db db;
  EpgRepo(this.db);

  static const maxAge = Duration(hours: 4);

  /// Storage horizon: panels happily return weeks of listings, but the
  /// guide shows today/tomorrow and sports search looks 7 days ahead, so
  /// anything outside now−1d … now+8d is dead weight in SQLite.
  static const horizonPast = Duration(days: 1);
  static const horizonFuture = Duration(days: 8);

  /// Provider descriptions can run to kilobytes of boilerplate; the
  /// programme sheet shows a few lines, so cap what we store.
  static const maxDescriptionChars = 600;

  bool _fresh(int id) {
    final r = db.raw.select('SELECT fetched_at FROM epg_fetch WHERE stream_id = ?', [id]);
    if (r.isEmpty) return false;
    return DateTime.now().millisecondsSinceEpoch - (r.first['fetched_at'] as int) < maxAge.inMilliseconds;
  }

  void _retrySoon(int id) {
    final nextTry = DateTime.now().millisecondsSinceEpoch -
        maxAge.inMilliseconds + const Duration(minutes: 5).inMilliseconds;
    db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)',
        [id, nextTry]);
  }

  static String? _capDescription(String description) {
    if (description.isEmpty) return null;
    final runes = description.runes;
    if (runes.length <= maxDescriptionChars) return description;
    return String.fromCharCodes(runes.take(maxDescriptionChars));
  }

  void _store(int id, List<EpgEntry> list) {
    if (list.isEmpty &&
        db.raw.select('SELECT 1 FROM epg WHERE stream_id = ? LIMIT 1', [id]).isNotEmpty) {
      _retrySoon(id);
      return;
    }
    // Horizon cap at store time. A non-empty response that filters to
    // nothing still replaces the channel's rows (they were all outside
    // the horizon, i.e. stale), unlike the empty-response guard above.
    final now = DateTime.now();
    final earliest = now.subtract(horizonPast);
    final latest = now.add(horizonFuture);
    final kept = list.where((e) => e.end.isAfter(earliest) && e.start.isBefore(latest)).toList();
    db.raw.execute('BEGIN');
    try {
      db.raw.execute('DELETE FROM epg WHERE stream_id = ?', [id]);
      final st = db.raw.prepare(
          'INSERT OR REPLACE INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, ?, ?)');
      for (final e in kept) {
        st.execute([
          id,
          e.start.millisecondsSinceEpoch,
          e.end.millisecondsSinceEpoch,
          e.title,
          _capDescription(e.description),
          normalizeForSearch(e.title),
        ]);
      }
      st.dispose();
      db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)',
          [id, DateTime.now().millisecondsSinceEpoch]);
      db.raw.execute('COMMIT');
    } catch (_) {
      db.raw.execute('ROLLBACK');
    }
  }

  /// Makes sure the given channels have fresh EPG, a few requests at a time.
  /// [force] refetches even fresh channels (the guide's Refresh action).
  Future<void> ensure(XtreamApi api, List<int> ids, {int concurrency = 6, bool force = false}) async {
    final todo = force ? List<int>.of(ids) : ids.where((id) => !_fresh(id)).toList();
    var i = 0;
    Future<void> worker() async {
      while (i < todo.length) {
        final id = todo[i++];
        try {
          List<EpgEntry> list;
          try {
            list = await api.fullEpg(id);
          } catch (_) {
            list = const [];
          }
          if (list.isEmpty) {
            list = (await api.shortEpg(id)).where((e) => e.end.isAfter(e.start)).toList();
          }
          _store(id, list);
        } catch (_) {
          // Preserve cached guide data and retry failed requests after a short cooldown.
          _retrySoon(id);
        }
      }
    }

    await Future.wait([for (var w = 0; w < concurrency; w++) worker()]);
    _maybePrune();
  }

  /// Drops programmes that ended before the horizon and stale fetch
  /// markers for channels with no stored programmes. Channels never
  /// revisited otherwise keep their rows forever.
  void prune({DateTime? at}) {
    final now = at ?? DateTime.now();
    db.raw.execute('DELETE FROM epg WHERE stop < ?',
        [now.subtract(horizonPast).millisecondsSinceEpoch]);
    // Orphan fetch markers: keep recent ones (they stop no-EPG channels
    // being refetched every visit), drop week-old ones.
    db.raw.execute(
      'DELETE FROM epg_fetch WHERE fetched_at < ? '
      'AND stream_id NOT IN (SELECT DISTINCT stream_id FROM epg)',
      [now.subtract(const Duration(days: 7)).millisecondsSinceEpoch],
    );
  }

  /// Weekly opportunistic prune, kv-guarded. Runs on the background
  /// isolate via [ensure], never on a read path.
  void _maybePrune() {
    final now = DateTime.now();
    final last = int.tryParse(db.getKv('epg_pruned_at') ?? '');
    if (last != null &&
        now.millisecondsSinceEpoch - last < const Duration(days: 7).inMilliseconds) {
      return;
    }
    prune(at: now);
    db.setKv('epg_pruned_at', '${now.millisecondsSinceEpoch}');
  }

  List<EpgProgram> forChannel(int id, DateTime from, DateTime to) => db.raw
      .select(
        'SELECT * FROM epg WHERE stream_id = ? AND stop > ? AND start < ? ORDER BY start',
        [id, from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
      )
      .map(_row)
      .toList();

  /// Whole guide page in one query: programmes per channel id (empty list
  /// for channels with no guide data in the window).
  Map<int, List<EpgProgram>> forChannels(List<int> ids, DateTime from, DateTime to) {
    final out = <int, List<EpgProgram>>{for (final id in ids) id: []};
    if (ids.isEmpty) return out;
    final rows = db.raw.select(
      'SELECT * FROM epg WHERE stream_id IN (${List.filled(ids.length, '?').join(',')}) '
      'AND stop > ? AND start < ? ORDER BY stream_id, start',
      [...ids, from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
    );
    for (final r in rows) {
      out[r['stream_id'] as int]?.add(_row(r));
    }
    return out;
  }

  /// When any of [ids] last got guide data, for the guide's empty state.
  DateTime? lastFetched(List<int> ids) {
    if (ids.isEmpty) return null;
    final r = db.raw.select(
      'SELECT MAX(fetched_at) AS m FROM epg_fetch WHERE stream_id IN (${List.filled(ids.length, '?').join(',')})',
      ids,
    );
    final m = r.isEmpty ? null : r.first['m'];
    return m is int ? DateTime.fromMillisecondsSinceEpoch(m) : null;
  }

  /// Programmes on the given channels whose (normalised) title contains any
  /// of [terms], from now on.
  List<EpgProgram> search(List<int> channels, List<String> terms, {Duration horizon = const Duration(days: 7)}) {
    if (channels.isEmpty || terms.isEmpty) return const [];
    final now = DateTime.now().subtract(const Duration(hours: 2)).millisecondsSinceEpoch;
    final until = DateTime.now().add(horizon).millisecondsSinceEpoch;
    final like = terms.map((_) => 'norm LIKE ?').join(' OR ');
    final rows = db.raw.select(
      'SELECT * FROM epg WHERE stream_id IN (${List.filled(channels.length, '?').join(',')}) '
      'AND stop > ? AND start < ? AND ($like) ORDER BY start',
      [...channels, now, until, ...terms.map((t) => '%${normalizeForSearch(t)}%')],
    );
    return rows.map(_row).toList();
  }

  EpgProgram _row(Map<String, dynamic> r) => EpgProgram(
        r['stream_id'] as int,
        DateTime.fromMillisecondsSinceEpoch(r['start'] as int),
        DateTime.fromMillisecondsSinceEpoch(r['stop'] as int),
        r['title'] as String,
        r['descr'] as String?,
      );
}

/// Fetches EPG for [ids] on a background isolate (JSON parsing of hundreds
/// of channels never touches the UI thread).
Future<void> refreshEpgInBackground(String dbPath, Account account, List<int> ids, {bool force = false}) {
  if (ids.isEmpty) return Future.value();
  return Isolate.run(() async {
    final db = Db.open(dbPath);
    try {
      await EpgRepo(db).ensure(XtreamApi(account), ids, force: force);
    } finally {
      db.raw.dispose();
    }
  });
}
