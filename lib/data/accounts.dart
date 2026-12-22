import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../core/db.dart';
import 'models.dart';

/// Where passwords live. The app uses the OS secure store (Keychain /
/// Credential Manager / Keystore); tests use [MemorySecretStore].
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};
  bool failing = false;

  @override
  Future<String?> read(String key) async {
    if (failing) throw StateError('secure storage unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (failing) throw StateError('secure storage unavailable');
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failing) throw StateError('secure storage unavailable');
    values.remove(key);
  }
}

/// The OS secure store (Keychain / Credential Manager / Keystore) refused
/// to save a password. Nothing was saved; the caller asks the person
/// whether to go on without saving it.
class SecureStoreUnavailable implements Exception {
  final Object cause;
  const SecureStoreUnavailable(this.cause);
  @override
  String toString() => 'Secure storage unavailable: $cause';
}

/// A saved Xtream playlist. Only non-secret fields; the password is in the
/// [SecretStore].
class AccountInfo {
  final String id;
  final String name;
  final String server;
  final String username;

  /// Paused playlists are left out of search, home rows and fallbacks, and
  /// never open by themselves; switching to one resumes it.
  final bool paused;

  const AccountInfo(
      {required this.id, required this.name, required this.server, required this.username, this.paused = false});

  AccountInfo copyWith({String? name, String? server, String? username, bool? paused}) => AccountInfo(
        id: id,
        name: name ?? this.name,
        server: server ?? this.server,
        username: username ?? this.username,
        paused: paused ?? this.paused,
      );

  /// One or two letters for the avatar chip (punctuation and symbols such
  /// as "—" in "Home — البيت" are skipped).
  String get initials {
    final words = name
        .split(RegExp(r'\s+'))
        .map((w) => w.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), ''))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return '?';
    if (words.length == 1) return words.first.characters2.toUpperCase();
    return '${words[0].characters1}${words[1].characters1}'.toUpperCase();
  }

  Map<String, String> toJson() =>
      {'id': id, 'name': name, 'server': server, 'username': username, if (paused) 'paused': '1'};

  factory AccountInfo.fromJson(Map<String, dynamic> j) => AccountInfo(
        id: '${j['id']}',
        name: '${j['name'] ?? ''}',
        server: '${j['server'] ?? ''}',
        username: '${j['username'] ?? ''}',
        paused: j['paused'] == '1' || j['paused'] == true,
      );
}

extension on String {
  String get characters1 => isEmpty ? '' : String.fromCharCodes(runes.take(1));
  String get characters2 => isEmpty ? '' : String.fromCharCodes(runes.take(2));
}

/// Default display name for a playlist: the server host.
String defaultAccountName(Account a) {
  final host = Uri.tryParse(a.base)?.host ?? '';
  return host.isEmpty ? a.username : host;
}

/// The list of playlists, the active one, and app-wide settings, kept in a
/// small global database next to one database file per playlist
/// (`sahra_<id>.db`). Each playlist's catalogue, EPG, favourites, progress,
/// history, hidden sections, home layout and player settings live only in
/// its own file, so playlists never see each other's data.
///
/// App-wide (global DB): playlist list, active playlist, language, theme.
/// Everything else, including Trakt and TMDB keys, is per playlist.
class AccountStore {
  final String dir;
  final Db global;
  final SecretStore secrets;

  /// Called when the secure store fails and a password falls back to the
  /// global database (the pre-multi-account behaviour).
  final void Function(String message)? log;

  AccountStore._(this.dir, this.global, this.secrets, this.log);

  static const globalFile = 'sahra_global.db';
  static const legacyFile = 'sahra.db';

  static String _secretKey(String id) => 'sahra.account.$id.password';
  /// Plaintext passwords written by builds before 57. Never written now;
  /// read only to move them into the secure store.
  static String _fallbackKey(String id) => 'pw:$id';

  /// Passwords kept for this run only, when the person chose to go on
  /// without the secure store. Never written to disk.
  final Map<String, String> _session = {};

  /// True when [id]'s password lives only in memory for this run.
  bool isUnsaved(String id) => _session.containsKey(id);

  /// Opens (or creates) the global database in [dir] and migrates a
  /// pre-multi-account install (single `sahra.db` with an `account` key).
  static Future<AccountStore> open(String dir, SecretStore secrets, {void Function(String)? log}) async {
    // The global database only ever holds kv (accounts, locale, theme,
    // password fallbacks); slim keeps it from growing catalog tables.
    final store = AccountStore._(dir, Db.open(p.join(dir, globalFile), slim: true), secrets, log);
    await store._migrateLegacy();
    return store;
  }

  String dbPath(String id) => p.join(dir, 'sahra_$id.db');

  List<AccountInfo> get accounts {
    final raw = global.getKv('accounts');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((m) => AccountInfo.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  void _save(List<AccountInfo> list) =>
      global.setKv('accounts', jsonEncode([for (final a in list) a.toJson()]));

  AccountInfo? byId(String id) {
    for (final a in accounts) {
      if (a.id == id) return a;
    }
    return null;
  }

  String? get activeId {
    final id = global.getKv('active_account');
    return id != null && byId(id) != null ? id : null;
  }

  set activeId(String? id) => global.setKv('active_account', id);

  static String _newId() {
    final r = Random.secure();
    return [for (var i = 0; i < 6; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  /// Saves [password] in the secure store. When the store fails, throws
  /// [SecureStoreUnavailable] unless [allowUnsaved], in which case the
  /// password is kept in memory for this run only. It is never written to
  /// the database as plain text.
  Future<void> _writePassword(String id, String password, {bool allowUnsaved = false}) async {
    try {
      await secrets.write(_secretKey(id), password);
      _session.remove(id);
      _dropFallback(id);
    } catch (e) {
      log?.call('Secure storage unavailable ($e).');
      if (!allowUnsaved) throw SecureStoreUnavailable(e);
      _session[id] = password;
      _dropFallback(id);
    }
  }

  void _dropFallback(String id) {
    if (global.getKv(_fallbackKey(id)) == null) return;
    global.raw.execute('PRAGMA secure_delete=ON');
    global.setKv(_fallbackKey(id), null);
  }

  Future<String?> _readPassword(String id) async {
    try {
      final v = await secrets.read(_secretKey(id));
      if (v != null) return v;
    } catch (e) {
      log?.call('Secure storage read failed ($e).');
    }
    final session = _session[id];
    if (session != null) return session;
    // A plaintext password from an older build: move it into the secure
    // store, and drop the plain copy once that worked.
    final legacy = global.getKv(_fallbackKey(id));
    if (legacy != null) {
      try {
        await secrets.write(_secretKey(id), legacy);
        _dropFallback(id);
      } catch (_) {}
    }
    return legacy;
  }

  /// The saved playlist for this server and user name, if any.
  AccountInfo? find(String server, String username) {
    String norm(String v) =>
        Account(server: v, username: '', password: '').base.toLowerCase();
    for (final a in accounts) {
      if (norm(a.server) == norm(server) && a.username.trim() == username.trim()) return a;
    }
    return null;
  }

  /// Full credentials for [id], or null if the playlist or its password is
  /// missing.
  Future<Account?> credentials(String id) async {
    final info = byId(id);
    if (info == null) return null;
    final pw = await _readPassword(id);
    if (pw == null) return null;
    return Account(server: info.server, username: info.username, password: pw);
  }

  Future<AccountInfo> add(Account a, {String? name, bool allowUnsaved = false}) async {
    final id = _newId();
    final info = AccountInfo(
      id: id,
      name: (name == null || name.trim().isEmpty) ? defaultAccountName(a) : name.trim(),
      server: a.server,
      username: a.username,
    );
    await _writePassword(id, a.password, allowUnsaved: allowUnsaved);
    _save([...accounts, info]);
    return info;
  }

  /// Renames or edits a playlist; pass [password] to change it.
  Future<void> update(AccountInfo info, {String? password, bool allowUnsaved = false}) async {
    if (password != null) await _writePassword(info.id, password, allowUnsaved: allowUnsaved);
    _save([for (final a in accounts) a.id == info.id ? info : a]);
  }

  /// Forgets a playlist and deletes its database. The caller must have
  /// closed that database first.
  Future<void> remove(String id) async {
    _save([for (final a in accounts) if (a.id != id) a]);
    if (global.getKv('active_account') == id) activeId = null;
    _session.remove(id);
    _dropFallback(id);
    try {
      await secrets.delete(_secretKey(id));
    } catch (_) {}
    for (final ext in ['', '-wal', '-shm']) {
      final f = File('${dbPath(id)}$ext');
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// Turns a single-account install into playlist #1 without losing data:
  /// the old `sahra.db` file becomes `sahra_<id>.db` (catalogue, EPG,
  /// favourites, progress and settings move with it), language and theme
  /// are copied to the global database, and the plaintext password moves to
  /// the secure store and is wiped from the old file. Safe to re-run after
  /// an interruption.
  Future<void> _migrateLegacy() async {
    if (global.getKv('legacy_migrated') == '1') return;
    final legacyPath = p.join(dir, legacyFile);
    final legacy = File(legacyPath);
    if (!legacy.existsSync()) {
      global.setKv('legacy_migrated', '1');
      return;
    }
    // An interrupted earlier run already registered the playlist.
    var id = global.getKv('legacy_migrating');
    final old = Db.open(legacyPath);
    try {
      for (final k in ['locale', 'theme']) {
        final v = old.getKv(k);
        if (v != null && global.getKv(k) == null) global.setKv(k, v);
      }
      final raw = old.getKv('account');
      if (id == null && raw != null) {
        final a = Account.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        id = _newId();
        // If the secure store is down, keep it for this run only; the
        // person signs in again next time rather than leaving it in plain text.
        await _writePassword(id, a.password, allowUnsaved: true);
        _save([
          ...accounts,
          AccountInfo(id: id, name: defaultAccountName(a), server: a.server, username: a.username),
        ]);
        activeId = id;
        global.setKv('legacy_migrating', id);
      }
      if (id != null) {
        // Wipe the plaintext password from the old file before it moves.
        old.raw.execute('PRAGMA secure_delete=ON');
        old.setKv('account', null);
        old.raw.execute('PRAGMA wal_checkpoint(TRUNCATE)');
      }
    } finally {
      old.raw.dispose();
    }
    if (id == null) {
      // Signed out before the update: nothing to move. Keep the file aside.
      _rename(legacyPath, '$legacyPath.unused');
      global.setKv('legacy_migrated', '1');
      return;
    }
    final target = dbPath(id);
    _rename(legacyPath, target);
    global.setKv('legacy_migrating', null);
    global.setKv('legacy_migrated', '1');
  }

  static void _rename(String from, String to) {
    for (final ext in ['', '-wal', '-shm']) {
      final f = File('$from$ext');
      if (!f.existsSync()) continue;
      final dest = File('$to$ext');
      if (dest.existsSync()) dest.deleteSync();
      f.renameSync('$to$ext');
    }
  }
}
