import '../core/normalize.dart';
import '../core/db.dart';
import 'models.dart';

class SeriesProgress {
  final int seriesId;
  final int watched;
  final int? total;
  final ProgressEntry latest;
  const SeriesProgress(this.seriesId, this.watched, this.total, this.latest);

  double get fraction => (total == null || total == 0) ? 0.0 : (watched / total!).clamp(0.0, 1.0);
  bool get finished => total != null && total! > 0 && watched >= total!;
}

/// Imported history must not overwrite newer local rewatch progress.
bool shouldImportTraktWatch(ProgressEntry? existing, int watchedAt) =>
    existing == null ||
    (!existing.watched && (existing.queued || existing.updatedAt < watchedAt));

/// Where to resume from a resume point saved on another device, as
/// `(positionMs, durationMs)`, or null when local progress should stay.
/// Remote wins only when it is clearly newer (a minute's grace absorbs this
/// device's own scrobble), not finished, and actually moves the position.
(int, int)? remoteResumePosition(ProgressEntry? local, {required double progress, required int pausedAt,
    int? runtimeMs}) {
  if (progress <= 0 || progress >= ProgressRepo.watchedThreshold * 100) return null;
  if (local != null) {
    if (local.watched) return null;
    if (!local.queued && local.updatedAt + 60000 >= pausedAt) return null;
  }
  final duration = local != null && local.durationMs > 1 ? local.durationMs : (runtimeMs ?? 0);
  if (duration <= 0) return null;
  final position = (duration * progress / 100).round();
  if (position < ProgressRepo.minResumeMs) return null;
  if (local != null && !local.queued && (local.positionMs - position).abs() < 15000) return null;
  return (position, duration);
}

/// Local watch-progress store. Every write is synchronous and durable.
class ProgressRepo {
  final Db db;
  ProgressRepo(this.db);

  static const watchedThreshold = 0.90;
  static const minResumeMs = 30000;

  /// Whether a title counts as finished at [posMs] of [durMs]: from the
  /// end credits when they're known, else within the last 5% (at least
  /// 30 s, at most 5 min). A fixed 90% would end a two-hour film with
  /// twelve minutes still to go.
  static bool isFinished(int posMs, int durMs, {int? creditsAtMs}) {
    if (durMs <= 0) return false;
    if (creditsAtMs != null && creditsAtMs > durMs ~/ 2 && posMs >= creditsAtMs) return true;
    final tail = (durMs * 0.05).round().clamp(30000, 300000);
    return durMs - posMs <= tail;
  }

  ProgressEntry? get(String key) {
    final r = db.raw.select('SELECT * FROM progress WHERE key = ?', [key]);
    return r.isEmpty ? null : ProgressEntry.fromRow(r.first);
  }

  /// Local ids of every watched movie, in one query (card badges).
  Set<int> watchedMovieIds() => {
        for (final r in db.raw
            .select("SELECT item_id FROM progress WHERE kind = 'movie' AND watched = 1"))
          if (r['item_id'] is int) r['item_id'] as int,
      };

  void save(ProgressEntry e) {
    db.raw.execute(
      'INSERT INTO progress(key, kind, item_id, series_id, season, episode, title, subtitle, '
      'image, ext, position_ms, duration_ms, watched, queued, updated_at) '
      'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(key) DO UPDATE SET '
      'title = excluded.title, subtitle = excluded.subtitle, image = excluded.image, '
      'ext = excluded.ext, position_ms = excluded.position_ms, duration_ms = excluded.duration_ms, '
      'watched = excluded.watched, queued = excluded.queued, updated_at = excluded.updated_at, hidden = 0',
      [
        e.key,
        e.kind,
        e.itemId,
        e.seriesId,
        e.season,
        e.episode,
        e.title,
        e.subtitle,
        e.image,
        e.ext,
        e.positionMs,
        e.durationMs,
        e.watched ? 1 : 0,
        e.queued ? 1 : 0,
        e.updatedAt,
      ],
    );
  }

  /// Queues an episode as "up next" unless it already has real progress.
  void queue(ProgressEntry e) {
    final existing = get(e.key);
    if (existing != null && (existing.watched || existing.positionMs >= minResumeMs)) {
      return;
    }
    save(e);
  }

  void setWatched(String key, bool watched) {
    db.raw.execute(
      'UPDATE progress SET watched = ?, queued = 0, updated_at = ? WHERE key = ?',
      [watched ? 1 : 0, DateTime.now().millisecondsSinceEpoch, key],
    );
  }

  void remove(String key) => db.raw.execute('DELETE FROM progress WHERE key = ?', [key]);

  /// Clears Continue Watching: unfinished in-progress/queued rows only.
  /// Watched history (badges, Trakt seeding) is kept. Returns rows removed.
  int clearContinueWatching() {
    final before = db.raw.select(
        'SELECT COUNT(*) AS c FROM progress WHERE watched = 0 AND hidden = 0 AND (position_ms >= ? OR queued = 1)',
        [minResumeMs]).first['c'] as int;
    // Queued-only rows were never watched: they go. Real progress is only
    // hidden, so history and the resume point stay.
    db.raw.execute('DELETE FROM progress WHERE watched = 0 AND queued = 1 AND position_ms < ?', [minResumeMs]);
    db.raw.execute('UPDATE progress SET hidden = 1 WHERE watched = 0 AND position_ms >= ?', [minResumeMs]);
    return before;
  }

  /// Takes one title off Continue Watching without losing its history or
  /// resume point; playing it again brings it back.
  void hide(String key) => db.raw.execute('UPDATE progress SET hidden = 1 WHERE key = ?', [key]);

  /// Series you've watched, most recent first (for the upcoming calendar).
  List<int> followedSeriesIds({int limit = 60}) => [
        for (final r in db.raw.select(
            'SELECT series_id FROM progress WHERE series_id IS NOT NULL GROUP BY series_id '
            'ORDER BY MAX(updated_at) DESC LIMIT ?',
            [limit]))
          r['series_id'] as int,
      ];

  /// Takes a whole series off Continue Watching (every episode row, so an
  /// older episode doesn't take its place). History stays; playing any
  /// episode again brings the series back.
  void hideSeries(int seriesId) =>
      db.raw.execute('UPDATE progress SET hidden = 1 WHERE series_id = ?', [seriesId]);

  /// Everything you've watched or started, newest first, a page at a time.
  /// [kind] is 'movie' or 'episode'; [query] matches the title or episode
  /// name; [since] keeps only what was watched after it.
  List<ProgressEntry> history({int limit = 100, int offset = 0, String? kind, String query = '', DateTime? since}) {
    final where = StringBuffer('(watched = 1 OR position_ms >= ?)');
    final args = <Object?>[minResumeMs];
    if (kind != null) {
      where.write(' AND kind = ?');
      args.add(kind);
    }
    if (since != null) {
      where.write(' AND updated_at >= ?');
      args.add(since.millisecondsSinceEpoch);
    }
    // key breaks ties, so pages never repeat or skip rows with one time.
    const order = 'ORDER BY updated_at DESC, key';
    final q = normalizeForSearch(query);
    if (q.isEmpty) {
      return [
        for (final r in db.raw.select('SELECT * FROM progress WHERE $where $order LIMIT ? OFFSET ?', [...args, limit, offset]))
          ProgressEntry.fromRow(r),
      ];
    }
    // Arabic-aware search (hamza forms, diacritics, spacing) runs on the
    // normalised title, which SQL can't do; history is small enough.
    final hits = <ProgressEntry>[];
    for (final r in db.raw.select('SELECT * FROM progress WHERE $where $order', args)) {
      final e = ProgressEntry.fromRow(r);
      if (normalizeForSearch('${e.title} ${e.subtitle ?? ''}').contains(q)) hits.add(e);
    }
    return hits.skip(offset).take(limit).toList();
  }

  /// The title played most recently (a movie, or the series of an episode),
  /// to seed "Picked for you".
  (MediaKind, int)? lastTitle() {
    final r = db.raw.select(
      'SELECT kind, item_id, series_id FROM progress WHERE position_ms >= ? OR watched = 1 '
      'ORDER BY updated_at DESC LIMIT 1',
      [minResumeMs],
    );
    if (r.isEmpty) return null;
    final row = r.first;
    final series = row['series_id'] as int?;
    if (series != null) return (MediaKind.series, series);
    if (row['kind'] == 'movie') return (MediaKind.movie, row['item_id'] as int);
    return null;
  }

  /// Unfinished items, newest first, one row per series.
  List<ProgressEntry> continueWatching({int limit = 20}) {
    final rows = db.raw.select(
      'SELECT * FROM progress WHERE watched = 0 AND hidden = 0 AND (position_ms >= ? OR queued = 1) '
      'ORDER BY updated_at DESC LIMIT 300',
      [minResumeMs],
    );
    final seenSeries = <int>{};
    final out = <ProgressEntry>[];
    for (final r in rows) {
      final e = ProgressEntry.fromRow(r);
      if (e.seriesId != null) {
        if (!seenSeries.add(e.seriesId!)) continue;
        // Skip if a newer row of the same series was already watched.
        final newer = db.raw.select(
          'SELECT 1 FROM progress WHERE series_id = ? AND updated_at > ? AND watched = 1 '
          'AND (season > ? OR (season = ? AND episode >= ?)) LIMIT 1',
          [e.seriesId, e.updatedAt, e.season ?? 0, e.season ?? 0, e.episode ?? 0],
        );
        if (newer.isNotEmpty) continue;
      }
      out.add(e);
      if (out.length >= limit) break;
    }
    return out;
  }

  Map<int, ProgressEntry> forSeries(int seriesId) {
    final rows = db.raw.select('SELECT * FROM progress WHERE series_id = ?', [seriesId]);
    return {for (final r in rows) (r['item_id'] as int): ProgressEntry.fromRow(r)};
  }

  ProgressEntry? latestForSeries(int seriesId) {
    final r = db.raw.select(
      'SELECT * FROM progress WHERE series_id = ? AND (queued = 0 OR watched = 1) '
      'ORDER BY updated_at DESC LIMIT 1',
      [seriesId],
    );
    return r.isEmpty ? null : ProgressEntry.fromRow(r.first);
  }

  // ---------- series-level tracking ----------

  void setSeriesTotal(int seriesId, int total) {
    if (total > 0) db.setKv('eps:$seriesId', '$total');
  }

  int? seriesTotal(int seriesId) => int.tryParse(db.getKv('eps:$seriesId') ?? '');

  int watchedCount(int seriesId) {
    final r = db.raw.select(
        'SELECT COUNT(*) AS n FROM progress WHERE series_id = ? AND watched = 1', [seriesId]);
    return r.first['n'] as int;
  }

  SeriesProgress? seriesProgress(int seriesId) {
    final latest = latestForSeries(seriesId);
    if (latest == null) return null;
    return SeriesProgress(seriesId, watchedCount(seriesId), seriesTotal(seriesId), latest);
  }

  /// Series you have started and not finished, most recent first.
  List<SeriesProgress> watchingSeries({int limit = 30}) {
    final rows = db.raw.select(
      'SELECT series_id, MAX(updated_at) AS last, SUM(watched) AS w FROM progress '
      'WHERE series_id IS NOT NULL AND (queued = 0 OR watched = 1) '
      'GROUP BY series_id ORDER BY last DESC LIMIT ?',
      [limit * 2],
    );
    final out = <SeriesProgress>[];
    for (final r in rows) {
      final sid = r['series_id'] as int;
      final latest = latestForSeries(sid);
      if (latest == null) continue;
      final p = SeriesProgress(sid, (r['w'] as int?) ?? 0, seriesTotal(sid), latest);
      if (p.finished) continue;
      out.add(p);
      if (out.length >= limit) break;
    }
    return out;
  }
}
