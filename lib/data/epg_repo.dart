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

  // Memo for the cards' "what's on now" lookups: ChannelCard/LiveNowCard call
  // forChannel(id, now, now + 1min) inside build(), so scrolling used to run
  // a SQLite SELECT per card per rebuild. Short windows are cached per
  // channel for the current minute bucket; hits are re-filtered against the
  // exact window, so a programme that has ended never lingers. The bucket
  // roll bounds staleness to a minute even when a background-isolate refresh
  // (which can't see this cache) rewrites the table.
  final Map<int, List<EpgProgram>> _nowCache = {};
  int _nowCacheBucket = -1;

  /// Drops the now/next memo. Call after an EPG refresh completes on another
  /// isolate (the guide does) so cards pick up fresh data immediately.
  void invalidateCache() => _nowCache.clear();

  /// The subset of [ids] whose cached EPG is still fresh, in one query.
  Set<int> _freshIds(List<int> ids) {
    if (ids.isEmpty) return const {};
    final cutoff = DateTime.now().millisecondsSinceEpoch - maxAge.inMilliseconds;
    final rows = db.raw.select(
      'SELECT stream_id FROM epg_fetch WHERE fetched_at > ? '
      'AND stream_id IN (${List.filled(ids.length, '?').join(',')})',
      [cutoff, ...ids],
    );
    return {for (final r in rows) r['stream_id'] as int};
  }

  void _retrySoon(int id) {
    final nextTry = DateTime.now().millisecondsSinceEpoch -
        maxAge.inMilliseconds + const Duration(minutes: 5).inMilliseconds;
    db.raw.execute('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)',
        [id, nextTry]);
  }

  void _store(int id, List<EpgEntry> list) {
    _nowCache.remove(id);
    if (list.isEmpty &&
        db.raw.select('SELECT 1 FROM epg WHERE stream_id = ? LIMIT 1', [id]).isNotEmpty) {
      _retrySoon(id);
      return;
    }
    db.raw.execute('BEGIN');
    try {
      db.raw.execute('DELETE FROM epg WHERE stream_id = ?', [id]);
      final st = db.raw.prepare(
          'INSERT OR REPLACE INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, ?, ?)');
      for (final e in list) {
        st.execute([
          id,
          e.start.millisecondsSinceEpoch,
          e.end.millisecondsSinceEpoch,
          e.title,
          e.description.isEmpty ? null : e.description,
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
    final fresh = force ? const <int>{} : _freshIds(ids);
    final todo = ids.where((id) => !fresh.contains(id)).toList();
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
  }

  List<EpgProgram> forChannel(int id, DateTime from, DateTime to) {
    // Short "what's on now" windows (the cards) go through the minute memo;
    // wide windows (guide timeline, tests) always query.
    if (to.difference(from) <= const Duration(minutes: 2)) {
      final bucket = from.millisecondsSinceEpoch ~/ Duration.millisecondsPerMinute;
      if (bucket != _nowCacheBucket) {
        _nowCache.clear();
        _nowCacheBucket = bucket;
      }
      final hit = _nowCache[id];
      if (hit != null) {
        return hit.where((p) => p.end.isAfter(from) && p.start.isBefore(to)).toList();
      }
      final result = _queryChannel(id, from, to);
      if (_nowCache.length > 2000) _nowCache.clear();
      _nowCache[id] = result;
      return result;
    }
    return _queryChannel(id, from, to);
  }

  List<EpgProgram> _queryChannel(int id, DateTime from, DateTime to) => db.raw
      .select(
        'SELECT * FROM epg WHERE stream_id = ? AND stop > ? AND start < ? ORDER BY start',
        [id, from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
      )
      .map(_row)
      .toList();

  /// Programmes for many channels in ONE query (the guide page), keyed by
  /// channel id; every requested id gets an entry, empty when no data.
  Map<int, List<EpgProgram>> forChannels(List<int> ids, DateTime from, DateTime to) {
    final result = <int, List<EpgProgram>>{for (final id in ids) id: <EpgProgram>[]};
    if (ids.isEmpty) return result;
    final rows = db.raw.select(
      'SELECT * FROM epg WHERE stream_id IN (${List.filled(ids.length, '?').join(',')}) '
      'AND stop > ? AND start < ? ORDER BY stream_id, start',
      [...ids, from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
    );
    for (final r in rows) {
      result[r['stream_id'] as int]?.add(_row(r));
    }
    return result;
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
