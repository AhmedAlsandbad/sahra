import '../core/db.dart';
import 'accounts.dart';

/// Sahra backup file: settings, favourites, progress and per-playlist
/// preferences. Passwords, API keys, Trakt tokens and caches are never
/// written, so the file is safe to keep in iCloud Drive or send to
/// yourself. Restoring needs the same playlists added first.
const kBackupFormat = 'sahra-backup';
const kBackupVersion = 1;

// Keys that hold secrets, belong to this device only, or are caches that
// rebuild by themselves.
const _skipExact = {
  'accounts', 'active_account', 'account', 'opensubtitles_key', 'tmdb_key',
  'synced_at', 'exp_date', 'max_connections', 'window_maximized', 'pip_w',
  'update_last', 'update_skip', 'epg_pruned_at', 'details_pruned_at',
  'legacy_migrated', 'legacy_migrating',
};
// sync_hash: the library itself is never in a backup, so a restored hash
// would tell the next sync that this device already holds that catalog.
const _skipPrefixes = ['trakt_', 'pw:', 'eps:', 'window_', 'sahra.account.', 'sync_hash'];

/// True when a settings key goes into a backup.
bool backupKeepsKey(String k) {
  final key = k.toLowerCase();
  if (_skipExact.contains(key)) return false;
  if (_skipPrefixes.any(key.startsWith)) return false;
  return !(key.contains('password') || key.contains('secret') || key.contains('token'));
}

Map<String, String> _kv(Db d) => {
      for (final r in d.raw.select('SELECT k, v FROM kv WHERE v IS NOT NULL'))
        if (backupKeepsKey(r['k'] as String)) r['k'] as String: r['v'] as String,
    };

/// One playlist's favourites, progress and preferences.
Map<String, dynamic> exportPlaylist(Db d) => {
      'kv': _kv(d),
      'favorites': [
        for (final r in d.raw.select('SELECT kind, id, added_at FROM favorites'))
          {'kind': r['kind'], 'id': r['id'], 'added_at': r['added_at']},
      ],
      'progress': [
        for (final r in d.raw.select('SELECT * FROM progress'))
          {for (final c in _progressCols) c: r[c]},
      ],
    };

const _progressCols = [
  'key', 'kind', 'item_id', 'series_id', 'season', 'episode', 'title', 'subtitle', 'image', 'ext',
  'position_ms', 'duration_ms', 'watched', 'queued', 'updated_at', 'hidden',
];

/// The whole backup. [playlists] pairs each saved playlist with its open
/// database.
Map<String, dynamic> buildBackup({
  required Db global,
  required List<(AccountInfo, Db)> playlists,
  DateTime? now,
}) =>
    {
      'format': kBackupFormat,
      'version': kBackupVersion,
      'created': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'settings': _kv(global),
      'playlists': [
        for (final (a, d) in playlists)
          {'name': a.name, 'server': a.server, 'username': a.username, ...exportPlaylist(d)},
      ],
    };

/// Same server and user name. Only the scheme and host ignore case (and a
/// trailing slash): a path or user name can be case-sensitive on the
/// provider, so "Ahmed" and "ahmed" stay two playlists.
String playlistKey(String server, String username) {
  var s = server.trim().replaceAll(RegExp(r'/+$'), '');
  final m = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*://)?([^/]*)(.*)$').firstMatch(s);
  if (m != null) s = '${(m[1] ?? '').toLowerCase()}${m[2]!.toLowerCase()}${m[3]}';
  return '$s|${username.trim()}';
}

String _looseKey(String server, String username) => playlistKey(server, username).toLowerCase();

int? _int(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);

/// A backed-up playlist read into plain rows. Reading never throws: an
/// entry of the wrong shape is skipped, so a restore is checked in full
/// before anything is written.
class _Playlist {
  final Map<String, String> kv = {};
  final List<List<Object?>> favorites = [];
  final List<List<Object?>> progress = [];

  _Playlist(Map p) {
    final kvIn = p['kv'];
    if (kvIn is Map) {
      kvIn.forEach((k, v) {
        if (k is String && v is String && backupKeepsKey(k)) kv[k] = v;
      });
    }
    final favs = p['favorites'];
    if (favs is List) {
      for (final f in favs) {
        if (f is! Map || f['kind'] is! String) continue;
        final id = _int(f['id']);
        if (id == null) continue;
        favorites.add([f['kind'], id, _int(f['added_at']) ?? 0]);
      }
    }
    final prog = p['progress'];
    if (prog is List) {
      for (final r in prog) {
        if (r is! Map || r['key'] is! String || r['kind'] is! String || r['title'] is! String) continue;
        final itemId = _int(r['item_id']);
        if (itemId == null) continue;
        progress.add([
          for (final c in _progressCols)
            switch (c) {
              'item_id' => itemId,
              // hidden: taken off Continue Watching; older backups lack it (0).
              'position_ms' || 'duration_ms' || 'watched' || 'queued' || 'updated_at' || 'hidden' =>
                _int(r[c]) ?? 0,
              'series_id' || 'season' || 'episode' => _int(r[c]),
              _ => r[c] is String ? r[c] : null,
            },
        ]);
      }
    }
  }

  void writeTo(Db d) {
    kv.forEach(d.setKv);
    for (final f in favorites) {
      d.raw.execute('INSERT OR IGNORE INTO favorites(kind, id, added_at) VALUES(?, ?, ?)', f);
    }
    final cols = _progressCols.join(', ');
    final marks = List.filled(_progressCols.length, '?').join(', ');
    final updates = [for (final c in _progressCols.skip(1)) '$c = excluded.$c'].join(', ');
    for (final r in progress) {
      d.raw.execute(
        'INSERT INTO progress($cols) VALUES($marks) '
        // Newer side wins; at the same watch time, a hide on either side
        // stays hidden (hiding doesn't move updated_at).
        'ON CONFLICT(key) DO UPDATE SET $updates WHERE excluded.updated_at > progress.updated_at '
        'OR (excluded.updated_at = progress.updated_at AND excluded.hidden > progress.hidden)',
        r,
      );
    }
  }
}

/// Merges a backed-up playlist into [d]: favourites are added, progress
/// keeps whichever side is newer, preferences are set.
void importPlaylist(Db d, Map<String, dynamic> p) => _inTransaction([d], () => _Playlist(p).writeTo(d));

/// Runs [body] with a transaction open on every database in [dbs]; if
/// anything fails, every one of them is rolled back.
void _inTransaction(List<Db> dbs, void Function() body) {
  final open = <Db>[];
  try {
    for (final d in dbs) {
      d.raw.execute('BEGIN IMMEDIATE');
      open.add(d);
    }
    body();
    for (final d in open) {
      d.raw.execute('COMMIT');
    }
    open.clear();
  } finally {
    for (final d in open) {
      try {
        d.raw.execute('ROLLBACK');
      } catch (_) {}
    }
  }
}

/// What a restore did.
class RestoreReport {
  final List<String> restored;

  /// Playlists in the backup that are not saved on this device (by name),
  /// or that fit more than one saved playlist.
  final List<String> missing;
  const RestoreReport(this.restored, this.missing);
}

/// Restores [json] into the global settings and every saved playlist that
/// matches one in the backup. [open] gives a playlist's database.
/// Throws [FormatException] when the file is not a Sahra backup. The whole
/// file is read first and written in one go, so a bad entry never leaves
/// a half-applied restore.
RestoreReport restoreBackup(
  Map<String, dynamic> json, {
  required Db global,
  required List<AccountInfo> saved,
  required Db Function(AccountInfo) open,
}) {
  if (json['format'] != kBackupFormat) throw const FormatException('Not a Sahra backup');
  final v = json['version'];
  if (v is! int || v > kBackupVersion) throw const FormatException('Made by a newer Sahra');
  final settings = <String, String>{};
  final settingsIn = json['settings'];
  if (settingsIn is Map) {
    settingsIn.forEach((k, v) {
      if (k is String && v is String && backupKeepsKey(k)) settings[k] = v;
    });
  }
  final exact = {for (final a in saved) playlistKey(a.server, a.username): a};
  final loose = <String, List<AccountInfo>>{};
  for (final a in saved) {
    (loose[_looseKey(a.server, a.username)] ??= []).add(a);
  }
  final missing = <String>[];
  final plan = <String, (AccountInfo, List<_Playlist>)>{};
  final lists = json['playlists'];
  if (lists is List) {
    for (final p in lists) {
      if (p is! Map) continue;
      final name = '${p['name'] ?? ''}';
      final server = '${p['server'] ?? ''}';
      final user = '${p['username'] ?? ''}';
      // An exact match first; a match that differs only in case counts
      // only when it fits exactly one saved playlist.
      final candidates = loose[_looseKey(server, user)] ?? const [];
      final a = exact[playlistKey(server, user)] ?? (candidates.length == 1 ? candidates.first : null);
      if (a == null) {
        missing.add(name);
        continue;
      }
      (plan[a.id] ??= (a, []))..$2.add(_Playlist(p));
    }
  }
  final targets = [for (final e in plan.values) (e.$1, open(e.$1), e.$2)];
  _inTransaction([global, for (final t in targets) t.$2], () {
    settings.forEach(global.setKv);
    for (final (_, d, ps) in targets) {
      for (final p in ps) {
        p.writeTo(d);
      }
    }
  });
  return RestoreReport([for (final t in targets) t.$1.name], missing);
}

/// Empties what belongs to one provider: the library, guide, favourites,
/// history and category settings. Player and display preferences stay.
void clearSourceData(Db d) {
  _inTransaction([d], () {
    for (final t in ['items', 'categories', 'search', 'details', 'epg', 'epg_fetch', 'favorites', 'progress']) {
      d.raw.execute('DELETE FROM $t');
    }
    d.raw.execute("DELETE FROM kv WHERE k LIKE 'sync_hash%' OR k LIKE 'cat_order:%' OR k LIKE 'cat_names:%' "
        "OR k LIKE 'eps:%' OR k LIKE 'intro:%' OR k LIKE 'intro_start:%' OR k LIKE 'credits_left:%' "
        "OR k IN ('synced_at', 'exp_date', 'max_connections')");
  });
}
