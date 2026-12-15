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
const _skipPrefixes = ['trakt_', 'pw:', 'eps:', 'window_', 'sahra.account.'];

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
  'position_ms', 'duration_ms', 'watched', 'queued', 'updated_at',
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

/// Same server and user name, ignoring case and a trailing slash.
String playlistKey(String server, String username) =>
    '${server.trim().toLowerCase().replaceAll(RegExp(r'/+$'), '')}|${username.trim().toLowerCase()}';

/// Merges a backed-up playlist into [d]: favourites are added, progress
/// keeps whichever side is newer, preferences are set.
void importPlaylist(Db d, Map<String, dynamic> p) {
  final kv = p['kv'];
  if (kv is Map) {
    kv.forEach((k, v) {
      if (k is String && v is String && backupKeepsKey(k)) d.setKv(k, v);
    });
  }
  final favs = p['favorites'];
  if (favs is List) {
    for (final f in favs) {
      if (f is! Map || f['kind'] is! String || f['id'] is! int) continue;
      d.raw.execute('INSERT OR IGNORE INTO favorites(kind, id, added_at) VALUES(?, ?, ?)',
          [f['kind'], f['id'], (f['added_at'] as num?)?.toInt() ?? 0]);
    }
  }
  final prog = p['progress'];
  if (prog is List) {
    final cols = _progressCols.join(', ');
    final marks = List.filled(_progressCols.length, '?').join(', ');
    final updates = [for (final c in _progressCols.skip(1)) '$c = excluded.$c'].join(', ');
    for (final r in prog) {
      if (r is! Map || r['key'] is! String || r['kind'] is! String || r['item_id'] is! int || r['title'] is! String) {
        continue;
      }
      d.raw.execute(
        'INSERT INTO progress($cols) VALUES($marks) '
        'ON CONFLICT(key) DO UPDATE SET $updates WHERE excluded.updated_at > progress.updated_at',
        [
          for (final c in _progressCols)
            switch (c) {
              'position_ms' || 'duration_ms' || 'watched' || 'queued' || 'updated_at' => (r[c] as num?)?.toInt() ?? 0,
              _ => r[c],
            },
        ],
      );
    }
  }
}

/// What a restore did.
class RestoreReport {
  final List<String> restored;

  /// Playlists in the backup that are not saved on this device (by name).
  final List<String> missing;
  const RestoreReport(this.restored, this.missing);
}

/// Restores [json] into the global settings and every saved playlist that
/// matches one in the backup. [open] gives a playlist's database.
/// Throws [FormatException] when the file is not a Sahra backup.
RestoreReport restoreBackup(
  Map<String, dynamic> json, {
  required Db global,
  required List<AccountInfo> saved,
  required Db Function(AccountInfo) open,
}) {
  if (json['format'] != kBackupFormat) throw const FormatException('Not a Sahra backup');
  final v = json['version'];
  if (v is! int || v > kBackupVersion) throw const FormatException('Made by a newer Sahra');
  final settings = json['settings'];
  if (settings is Map) {
    settings.forEach((k, v) {
      if (k is String && v is String && backupKeepsKey(k)) global.setKv(k, v);
    });
  }
  final byKey = {for (final a in saved) playlistKey(a.server, a.username): a};
  final restored = <String>[];
  final missing = <String>[];
  final lists = json['playlists'];
  if (lists is List) {
    for (final p in lists) {
      if (p is! Map<String, dynamic>) continue;
      final name = '${p['name'] ?? ''}';
      final a = byKey[playlistKey('${p['server'] ?? ''}', '${p['username'] ?? ''}')];
      if (a == null) {
        missing.add(name);
        continue;
      }
      importPlaylist(open(a), p);
      restored.add(a.name);
    }
  }
  return RestoreReport(restored, missing);
}
