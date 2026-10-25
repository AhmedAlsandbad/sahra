import '../core/db.dart';
import 'models.dart';

/// Local watch-progress store. Every write is synchronous and durable.
class ProgressRepo {
  final Db db;
  ProgressRepo(this.db);

  static const watchedThreshold = 0.90;
  static const minResumeMs = 30000;

  ProgressEntry? get(String key) {
    final r = db.raw.select('SELECT * FROM progress WHERE key = ?', [key]);
    return r.isEmpty ? null : ProgressEntry.fromRow(r.first);
  }

  void save(ProgressEntry e) {
    db.raw.execute(
      'INSERT INTO progress(key, kind, item_id, series_id, season, episode, title, subtitle, '
      'image, ext, position_ms, duration_ms, watched, queued, updated_at) '
      'VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(key) DO UPDATE SET '
      'title = excluded.title, subtitle = excluded.subtitle, image = excluded.image, '
      'ext = excluded.ext, position_ms = excluded.position_ms, duration_ms = excluded.duration_ms, '
      'watched = excluded.watched, queued = excluded.queued, updated_at = excluded.updated_at',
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

  /// Unfinished items, newest first, one row per series.
  List<ProgressEntry> continueWatching({int limit = 20}) {
    final rows = db.raw.select(
      'SELECT * FROM progress WHERE watched = 0 AND (position_ms >= ? OR queued = 1) '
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
}
