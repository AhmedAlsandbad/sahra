import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:local_notifier/local_notifier.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/db.dart';
import '../core/normalize.dart' show extractYear, dedupeKeyOf, displayTitle, normalizeForSearch;
import '../core/smart_names.dart';
import '../core/theme.dart';
import '../data/accounts.dart';
import '../data/backup.dart';
import '../data/catalog_repo.dart';
import '../data/catalog_sync.dart';
import '../data/epg_repo.dart';
import '../data/models.dart';
import '../data/progress_repo.dart';
import '../data/tmdb.dart';
import '../data/trakt.dart';
import '../data/xtream_api.dart';
import '../ui/widgets/cached_image.dart';
import 'idle_timers.dart';
import 'new_episodes.dart';
import 'prefs.dart';
import 'secure_secrets.dart';

/// App-level commands from the macOS menu bar (and other global sources).
enum AppCommand { settings, search, playPause, nextChannel, previousChannel, fullscreen, goHome, goSeries, goMovies, goLive, shortcuts }

class SyncState {
  final bool running;
  final String? error;
  const SyncState({this.running = false, this.error});
}

/// App-wide state. `notifyListeners` only fires for account / locale changes;
/// high-frequency signals use dedicated [ValueNotifier]s.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState._();
  static final AppState instance = AppState._();

  /// Database of the active playlist (or the global database while no
  /// playlist exists). Swapped by [switchAccount], so always read these
  /// through `AppState.instance` instead of caching them.
  late Db db;
  late CatalogRepo catalog;
  late ProgressRepo progress;
  late TraktService trakt;
  late TmdbService tmdb;
  late Prefs prefs;
  late EpgRepo epg;
  bool _epgBound = false;

  /// EPG repo when a playlist/global DB is bound, else null — cards
  /// can build before bind (tests, first frame) and must not crash.
  EpgRepo? get epgOrNull => _epgBound ? epg : null;

  /// Saved playlists, the active one and app-wide settings.
  late final AccountStore accounts;
  AccountInfo? activeAccount;

  /// Bumped when home layout / hidden sections change.
  final layoutTick = ValueNotifier<int>(0);

  Account? account;
  XtreamApi? _api;

  /// Locale as its own listenable so locale-only surfaces (the macOS menu
  /// bar) don't rebuild on every account/theme notification.
  final localeListenable = ValueNotifier<Locale>(const Locale('ar'));
  Locale get locale => localeListenable.value;
  set locale(Locale v) => localeListenable.value = v;

  final catalogTick = ValueNotifier<int>(0);
  final progressTick = ValueNotifier<int>(0);
  final traktTick = ValueNotifier<int>(0);
  final sync = ValueNotifier<SyncState>(const SyncState());

  /// Root navigator, so a reminder can open the player from anywhere.
  final navigatorKey = GlobalKey<NavigatorState>();

  Timer? _catalogRefreshTimer;
  Timer? _reminderTimer;
  Timer? _traktDeferred;
  int _activePlayers = 0;

  /// Catalog syncs in flight, keyed by database path. A sync runs on its
  /// own isolate against its own database file, so switching playlist
  /// never waits for one: it finishes in the background and its result is
  /// applied only if that playlist is still (or again) the active one.
  final _catalogSyncs = <String, Future<void>>{};

  /// Serializes account mutations (switch / pause / remove / login /
  /// edit). Each public entry point enqueues its unlocked `_*` body, so
  /// bodies may call each other directly without deadlocking on the
  /// queue they already hold, while two mutations started back-to-back
  /// (e.g. switch to a playlist, then remove it) run strictly in order
  /// and can never interleave half-swapped state.
  Future<void> _accountQueue = Future<void>.value();

  Future<T> _serializeAccount<T>(Future<T> Function() op) {
    final result = _accountQueue.then((_) => op());
    // The queue itself never fails: one mutation throwing (bad login…)
    // must not wedge every later one.
    _accountQueue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Menu-bar commands; screens that can handle one listen here.
  final commands = StreamController<AppCommand>.broadcast();

  bool get isPlaying => _activePlayers > 0;

  void playbackStarted() => _activePlayers++;
  void playbackFinished() {
    if (_activePlayers > 0) _activePlayers--;
  }

  /// Arms a one-shot timer for the moment the catalog goes stale, instead
  /// of waking hourly to ask. [retryIn] re-arms after a blocked or failed
  /// refresh.
  void _scheduleCatalogRefresh([Duration? retryIn]) {
    _catalogRefreshTimer?.cancel();
    if (account == null) return;
    final delay = retryIn ??
        catalogRefreshDelay(
          syncedAt: catalog.syncedAt,
          now: DateTime.now(),
          staleAfter: CatalogRepo.staleAfter,
        );
    _catalogRefreshTimer = Timer(delay, _catalogRefreshDue);
  }

  void _catalogRefreshDue() {
    if (account == null) return;
    // Same gates as the old hourly check: never refresh under playback or
    // on top of a running sync — just look again later.
    if (_activePlayers > 0 || _catalogSyncs.containsKey(db.path)) {
      _scheduleCatalogRefresh(const Duration(minutes: 15));
      return;
    }
    if (catalog.isStale) {
      unawaited(refreshCatalog());
    } else {
      _scheduleCatalogRefresh();
    }
  }

  XtreamApi get api => _api!;

  int? _maxConnections;
  Future<int>? _maxConnectionsLookup;

  void _storeMaxConnections(Map<String, dynamic> info) {
    _maxConnections = parseMaxConnections(info);
    db.setKv('max_connections', '$_maxConnections');
  }

  /// How many streams the active playlist allows at once. Asked from the
  /// provider once and kept; a failed lookup counts as one.
  Future<int> maxConnections() {
    final known = _maxConnections ?? int.tryParse(db.getKv('max_connections') ?? '');
    if (known != null) return Future.value(_maxConnections = known);
    final api = _api;
    if (api == null) return Future.value(1);
    return _maxConnectionsLookup ??= api.authenticate().then((info) {
      if (_api == api) _storeMaxConnections(info);
      return parseMaxConnections(info);
    }, onError: (Object _) => 1).whenComplete(() => _maxConnectionsLookup = null);
  }

  Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    await initWith(dir.path, const SecureSecretStore());
  }

  /// [init] with an explicit data folder and secret store (used by the
  /// widget-test screenshot suite).
  Future<void> initWith(String dir, SecretStore secrets) async {
    await Directory(dir).create(recursive: true);
    accounts = await AccountStore.open(dir, secrets, log: (m) => debugPrint('accounts: $m'));
    await DiskCachedImage.init(p.join(dir, 'images'));

    locale = Locale(accounts.global.getKv('locale') ?? 'ar');
    SmartNames.enabled = accounts.global.getKv('smart_names') != '0';
    _applyTheme();
    if (!_watchingSystemTheme) {
      _watchingSystemTheme = true;
      WidgetsBinding.instance.addObserver(this);
    }
    final id = accounts.activeId ?? (accounts.accounts.isEmpty ? null : accounts.accounts.first.id);
    if (id == null || !await _activate(id)) _bind(accounts.global);
  }

  void _bind(Db d) {
    // Variant ids are per-playlist: never carry them across a bind.
    liveVariants.clear();
    db = d;
    catalog = CatalogRepo(d);
    progress = ProgressRepo(d);
    trakt = TraktService(d);
    tmdb = TmdbService(d, catalog);
    prefs = Prefs(d);
    epg = EpgRepo(d);
    _epgBound = true;
  }

  static Db _openDb(String dbPath) {
    try {
      return Db.open(dbPath);
    } catch (_) {
      // Corrupted database: keep a copy aside and start fresh instead of crashing.
      final f = File(dbPath);
      if (f.existsSync()) f.renameSync('$dbPath.broken-${DateTime.now().millisecondsSinceEpoch}');
      for (final ext in ['-wal', '-shm']) {
        final side = File('$dbPath$ext');
        if (side.existsSync()) side.deleteSync();
      }
      return Db.open(dbPath);
    }
  }

  /// Opens playlist [id] and makes it the active one. Returns false if its
  /// credentials are missing.
  Future<bool> _activate(String id) async {
    final info = accounts.byId(id);
    final acc = await accounts.credentials(id);
    if (info == null || acc == null) return false;
    final dbPath = accounts.dbPath(id);
    _bind(_openDb(dbPath));
    accounts.activeId = id;
    activeAccount = info;
    account = acc;
    _api = XtreamApi(acc);
    _maxConnections = null;
    // A sync for this playlist may still be running from before a switch
    // away and back; the indicator (and the refresh guard) reflects it.
    sync.value = SyncState(running: _catalogSyncs.containsKey(dbPath));
    if (catalog.isStale || catalog.isEmpty) {
      unawaited(refreshCatalog());
    } else {
      final activatedDb = db;
      unawaited(backfillDerived(dbPath).then((n) {
        if (n > 0 && identical(db, activatedDb)) catalogTick.value++;
      }, onError: (_) {}));
    }
    _scheduleCatalogRefresh();
    armReminders();
    if (trakt.connected) _deferTraktSync(acc, db);
    return true;
  }

  /// Trakt watched/playback/watchlist used to fire alongside the catalog
  /// sync on every activation — up to six requests plus JSON work competing
  /// with the first frame. Catalog goes first; Trakt follows after a short
  /// delay and once any running sync settles. Identity guards make a
  /// playlist switch in the meantime a no-op (the timer is also cancelled
  /// in [_deactivate]).
  void _deferTraktSync(Account acc, Db activatedDb) {
    _traktDeferred?.cancel();
    _traktDeferred = Timer(const Duration(seconds: 5), () async {
      while (_catalogSyncs.containsKey(activatedDb.path)) {
        await _catalogSyncs[activatedDb.path];
        if (account != acc || !identical(db, activatedDb)) return;
      }
      if (account != acc || !identical(db, activatedDb) || !trakt.connected) return;
      unawaited(syncTraktWatched());
      unawaited(syncTraktWatchlist());
    });
  }

  /// Stops background work on the current playlist and closes its players.
  /// A catalog sync in flight is NOT awaited: it writes only to its own
  /// database file from its own isolate, so the switch proceeds at once
  /// and [refreshCatalog]'s completion is identity-guarded. (Deleting a
  /// playlist is the one case that still waits — see [removeAccount].)
  // Read-only connections to the other saved playlists, opened on the
  // first search across playlists and closed whenever playlists change.
  final Map<String, Db> _peerDbs = {};

  void _closePeers([String? only]) {
    final ids = only == null ? _peerDbs.keys.toList() : [only];
    for (final id in ids) {
      final d = _peerDbs.remove(id);
      try {
        d?.raw.dispose();
      } catch (_) {}
    }
  }

  /// Runs [read] against every saved playlist except the active one,
  /// through a read-only connection. A playlist whose database can't be
  /// read is skipped (and its connection dropped).
  List<T> _readPeers<T>(Iterable<T> Function(AccountInfo account, Db db) read) {
    final out = <T>[];
    for (final a in accounts.accounts) {
      if (a.id == activeAccount?.id || a.paused) continue;
      final path = accounts.dbPath(a.id);
      if (!File(path).existsSync()) continue;
      try {
        final d = _peerDbs[a.id] ??= Db.openReader(path);
        out.addAll(read(a, d));
      } catch (_) {
        _closePeers(a.id);
      }
    }
    return out;
  }

  /// Searches every saved playlist except the active one. Results keep
  /// their playlist so the caller can switch to it before opening one.
  List<PeerResult> searchOtherPlaylists(String query, {int perPlaylist = 60}) => _readPeers(
      (a, d) => [for (final m in CatalogRepo(d).search(query, limit: perPlaylist)) PeerResult(a, m)]);

  /// The same movie or show (title + year) in another saved playlist, for
  /// when the active playlist cannot load it.
  PeerResult? sameTitleElsewhere(MediaItem item) {
    for (final r in _readPeers((a, d) {
      final m = sameTitle(CatalogRepo(d).search(item.name, limit: 60, kind: item.kind),
          kind: item.kind, title: item.name, year: item.year, tmdb: item.tmdb);
      return [if (m != null) PeerResult(a, m)];
    })) {
      return r;
    }
    return null;
  }

  /// Whether the active playlist has this movie or series (same title and
  /// year), so a row from the other playlists can leave it out.
  bool hasHere(MediaItem m) {
    if (activeAccount == null) return false;
    return db.raw.select('SELECT 1 FROM items WHERE kind = ? AND dkey = ? LIMIT 1',
        [m.kind.key, m.dedupeKey]).isNotEmpty;
  }

  /// Unfinished titles from the other playlists, newest first, so the home
  /// page can carry on what was started there.
  List<PeerProgress> continueInOtherPlaylists({int perPlaylist = 12, int limit = 20}) {
    final all = _readPeers((a, d) {
      final catalog = CatalogRepo(d);
      return [
        for (final e in ProgressRepo(d).continueWatching(limit: perPlaylist))
          if ((e.kind == 'movie'
                  ? catalog.item(MediaKind.movie, e.itemId)
                  : e.seriesId == null
                      ? null
                      : catalog.item(MediaKind.series, e.seriesId!))
              case final m?)
            PeerProgress(a, e, m),
      ];
    })
      ..sort((x, y) => y.entry.updatedAt.compareTo(x.entry.updatedAt));
    return dedupePeers(all, (p) => p.item).take(limit).toList();
  }

  /// The newest series and movies in the other playlists that the active
  /// playlist doesn't have.
  List<PeerResult> newInOtherPlaylists({int perKind = 40, int limit = 30}) {
    final all = _readPeers((a, d) {
      final catalog = CatalogRepo(d);
      return [
        for (final kind in [MediaKind.series, MediaKind.movie])
          for (final m in catalog.recent(kind, limit: perKind)) PeerResult(a, m),
      ];
    })
      ..sort((x, y) => y.item.added.compareTo(x.item.added));
    return dedupePeers(all.where((r) => !hasHere(r.item)), (r) => r.item).take(limit).toList();
  }

  /// Makes [p]'s playlist the active one, then resumes where it stopped.
  Future<void> resumeFromPlaylist(
      PeerProgress p, Future<void> Function(BuildContext, ProgressEntry) resume) async {
    await switchAccount(p.account.id);
    if (activeAccount?.id != p.account.id) return;
    final ctx = navigatorKey.currentContext;
    if (ctx != null && ctx.mounted) await resume(ctx, p.entry);
}

  /// Looks for the same title in the other saved playlists and returns a
  /// stream URL for it there, without switching the active playlist.
  /// Movies and shows match by title + year, channels by name; an episode
  /// is found by its season and number in that playlist's copy of the show.
  /// [skip] lists playlists already tried for this title.
  Future<PeerSource?> findInOtherPlaylists({
    required String kind,
    required String title,
    String? year,
    String? tmdb,
    int? season,
    int? episode,
    Set<String> skip = const {},
  }) async {
    final mk = switch (kind) {
      'live' => MediaKind.live,
      'movie' => MediaKind.movie,
      _ => MediaKind.series,
    };
    if (mk == MediaKind.series && (season == null || episode == null)) return null;
    final startedOn = activeAccount?.id;
    for (final a in accounts.accounts) {
      if (a.id == startedOn || a.paused || skip.contains(a.id)) continue;
      final path = accounts.dbPath(a.id);
      if (!File(path).existsSync()) continue;
      MediaItem? match;
      try {
        final d = _peerDbs[a.id] ??= Db.openReader(path);
        match = sameTitle(CatalogRepo(d).search(title, limit: 60, kind: mk),
            kind: mk, title: title, year: year, tmdb: tmdb);
      } catch (_) {
        _closePeers(a.id);
      }
      if (match == null) continue;
      final acc = await accounts.credentials(a.id);
      if (acc == null || activeAccount?.id != startedOn) continue;
      final client = http.Client();
      final api = XtreamApi(acc, client);
      try {
        switch (mk) {
          case MediaKind.live:
            return PeerSource(a, api.liveUrl(match.id));
          case MediaKind.movie:
            return PeerSource(a, api.movieUrl(match.id, match.ext ?? 'mp4'));
          case MediaKind.series:
            final info = await api.seriesInfo(match.id);
            for (final e in parseEpisodes(info)) {
              if (e.season == season && e.number == episode) {
                return PeerSource(a, api.episodeUrl(e.id, e.ext));
              }
            }
        }
      } catch (_) {
        // This playlist could not list the episodes; try the next one.
      } finally {
        client.close();
      }
    }
    return null;
  }

  /// Makes [account] the active playlist, then opens [item] from it.
  Future<void> openFromPlaylist(PeerResult r, void Function(BuildContext, MediaItem) open) async {
    await switchAccount(r.account.id);
    if (activeAccount?.id != r.account.id) return;
    final ctx = navigatorKey.currentContext;
    if (ctx != null && ctx.mounted) open(ctx, r.item);
  }

  Future<Db?> _deactivate() async {
    liveVariants.clear();
    _closePeers();
    _catalogRefreshTimer?.cancel();
    _reminderTimer?.cancel();
    _reminderTimer = null;
    _traktDeferred?.cancel();
    _traktDeferred = null;
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
    final old = activeAccount == null ? null : db;
    activeAccount = null;
    account = null;
    _api = null;
    sync.value = const SyncState();
    return old;
  }

  void _changed() {
    catalogTick.value++;
    progressTick.value++;
    traktTick.value++;
    layoutTick.value++;
    notifyListeners();
  }

  /// Old databases are closed a little later, so in-flight reads (EPG,
  /// artwork lookups) on the previous playlist finish cleanly.
  void _closeLater(Db? d) {
    if (d == null || identical(d, accounts.global)) return;
    final syncing = _catalogSyncs[d.path];
    if (syncing != null) {
      // The sync isolate is still writing this file; close after it lands.
      unawaited(syncing.then((_) => _closeLater(d)));
      return;
    }
    Timer(const Duration(minutes: 2), () {
      if (identical(d, db)) return; // active again under this handle
      try {
        d.raw.dispose();
      } catch (_) {}
    });
  }

  /// Switches to another saved playlist: closes players, swaps the
  /// database and reloads everything.
  /// Pauses or resumes a playlist. Pausing the open one switches to the
  /// next playlist that isn't paused; with none, nothing changes and this
  /// returns false.
  Future<bool> setPlaylistPaused(String id, bool paused) =>
      _serializeAccount(() => _setPlaylistPaused(id, paused));

  Future<bool> _setPlaylistPaused(String id, bool paused) async {
    final info = accounts.byId(id);
    if (info == null || info.paused == paused) return info != null;
    if (paused && activeAccount?.id == id) {
      final next = accounts.accounts.where((a) => a.id != id && !a.paused).firstOrNull;
      if (next == null) return false;
      await accounts.update(info.copyWith(paused: true));
      await _switchAccount(next.id);
      if (activeAccount?.id == id) {
        await accounts.update(info.copyWith(paused: false));
        _changed();
        return false;
      }
    } else {
      await accounts.update(info.copyWith(paused: paused));
      if (activeAccount?.id == id) activeAccount = accounts.byId(id);
    }
    if (paused) _closePeers(id);
    _changed();
    return true;
  }

  Future<void> switchAccount(String id) => _serializeAccount(() => _switchAccount(id));

  Future<void> _switchAccount(String id) async {
    if (activeAccount?.id == id) return;
    // Choosing a paused playlist resumes it.
    if (accounts.byId(id) case final info? when info.paused) {
      await accounts.update(info.copyWith(paused: false));
    }
    final previous = activeAccount?.id;
    final old = await _deactivate();
    if (!await _activate(id)) {
      // Missing credentials: go back to where we were.
      if (previous == null || !await _activate(previous)) _bind(accounts.global);
    }
    _closeLater(old);
    _changed();
  }

  /// Adds a playlist after checking the credentials, and switches to it.
  ///
  /// Throws [SecureStoreUnavailable] when the password can't be saved
  /// securely; call again with [allowUnsaved] once the person agrees to
  /// go on without saving it. Signing in again to a playlist that is
  /// already saved (e.g. its password wasn't kept) reuses it and its library.
  Future<void> login(Account a, {String? name, bool allowUnsaved = false}) =>
      _serializeAccount(() => _login(a, name: name, allowUnsaved: allowUnsaved));

  Future<void> _login(Account a, {String? name, bool allowUnsaved = false}) async {
    final api = XtreamApi(a);
    final info = await api.authenticate();
    final existing = accounts.find(a.server, a.username);
    final AccountInfo added;
    if (existing != null) {
      await accounts.update(existing, password: a.password, allowUnsaved: allowUnsaved);
      added = existing;
    } else {
      added = await accounts.add(a, name: name, allowUnsaved: allowUnsaved);
    }
    final old = await _deactivate();
    await _activate(added.id);
    db.setKv('exp_date', '${info['exp_date'] ?? ''}');
    _storeMaxConnections(info);
    _closeLater(old);
    _changed();
  }

  /// Renames a playlist and/or changes its credentials (verified first).
  Future<void> editAccount(AccountInfo info, {Account? credentials, bool allowUnsaved = false}) =>
      _serializeAccount(() => _editAccount(info, credentials: credentials, allowUnsaved: allowUnsaved));

  Future<void> _editAccount(AccountInfo info, {Account? credentials, bool allowUnsaved = false}) async {
    if (credentials != null) {
      final res = await XtreamApi(credentials).authenticate();
      final before = accounts.accounts.where((a) => a.id == info.id).firstOrNull;
      // A new server or user name is a new source, not a new password: its
      // ids mean other titles, so the old library, favourites and history
      // go, after any sync still running with the old login has landed.
      final newSource = before != null &&
          playlistKey(before.server, before.username).toLowerCase() !=
              playlistKey(credentials.server, credentials.username).toLowerCase();
      info = info.copyWith(server: credentials.server, username: credentials.username);
      await accounts.update(info, password: credentials.password, allowUnsaved: allowUnsaved);
      final active = activeAccount?.id == info.id;
      if (active) {
        account = credentials;
        _api = XtreamApi(credentials);
      }
      if (newSource) {
        final path = accounts.dbPath(info.id);
        await _catalogSyncs[path];
        if (active) {
          clearSourceData(db);
        } else if (File(path).existsSync()) {
          final d = Db.open(path);
          try {
            clearSourceData(d);
          } finally {
            d.raw.dispose();
          }
        }
      }
      if (active) {
        db.setKv('exp_date', '${res['exp_date'] ?? ''}');
        _storeMaxConnections(res);
        if (newSource) {
          catalogTick.value++;
          bumpProgress();
          unawaited(refreshCatalog());
        }
      }
    } else {
      await accounts.update(info);
    }
    if (activeAccount?.id == info.id) activeAccount = info;
    notifyListeners();
  }

  /// Forgets a playlist and deletes its library, favourites and history.
  /// Removing the active one switches to another playlist, or to sign-in.
  Future<void> removeAccount(String id) => _serializeAccount(() => _removeAccount(id));

  Future<void> _removeAccount(String id) async {
    _closePeers(id);
    if (activeAccount?.id == id) {
      final old = await _deactivate();
      final others = accounts.accounts.where((a) => a.id != id);
      final next = others.where((a) => !a.paused).firstOrNull ?? others.firstOrNull;
      if (next == null || !await _activate(next.id)) {
        _bind(accounts.global);
        accounts.activeId = null;
      }
      // The switch above already happened; only the file deletion waits
      // for a sync still writing to it.
      if (old != null) await _catalogSyncs[old.path];
      // Closed now: its file is deleted below.
      try {
        old?.raw.dispose();
      } catch (_) {}
    }
    // Deleting a playlist another sync is still writing (switched away
    // from, then removed) waits for that sync; the switch itself never did.
    await _catalogSyncs[accounts.dbPath(id)];
    await accounts.remove(id);
    _changed();
  }

  /// Signs out of the active playlist (removes it, as before).
  Future<void> logout() async {
    final id = activeAccount?.id;
    if (id != null) await removeAccount(id);
  }

  /// Refreshes the active playlist's catalog on a background isolate.
  /// Everything is captured up front (account, database, path): if the
  /// user switches playlist mid-sync, the sync keeps writing only to its
  /// own database file and the completion touches UI state, ticks and
  /// alerts only when that playlist is the active one again.
  Future<void> refreshCatalog() async {
    final acc = account;
    if (acc == null || _catalogSyncs.containsKey(db.path)) return;
    final syncDb = db;
    final path = db.path;
    final accountId = activeAccount?.id;
    bool isCurrent() => activeAccount?.id == accountId && db.path == path;
    sync.value = const SyncState(running: true);
    final finished = Completer<void>();
    _catalogSyncs[path] = finished.future;
    var failed = false;
    try {
      final before = _followedStamps(syncDb);
      await runCatalogSync(path, acc);
      final stamp = '${DateTime.now().millisecondsSinceEpoch}';
      if (isCurrent()) {
        db.setKv('synced_at', stamp);
        sync.value = const SyncState();
        if (before != null) _alertNewEpisodes(before);
      } else if (File(path).existsSync()) {
        // Still record the sync in its own database so returning to this
        // playlist doesn't immediately re-sync. The handle is kept alive
        // until the sync lands by _closeLater; a deleted playlist's file
        // is gone and skipped.
        try {
          syncDb.setKv('synced_at', stamp);
        } catch (_) {}
      }
    } catch (e) {
      failed = true;
      if (isCurrent()) sync.value = SyncState(error: '$e');
    }
    if (identical(_catalogSyncs[path], finished.future)) _catalogSyncs.remove(path);
    if (isCurrent()) {
      catalogTick.value++;
      // Success: arm for the next staleness deadline. Failure: back off
      // instead of retrying a dead provider in a tight loop.
      _scheduleCatalogRefresh(failed ? const Duration(minutes: 15) : null);
    }
    finished.complete();
  }

  Map<int, int>? _followedStamps(Db d) {
    try {
      return followedSeriesStamps(d);
    } catch (_) {
      return null;
    }
  }

  /// After a library refresh: a system notification for followed series
  /// that got new episodes (Settings > Playback can turn it off).
  void _alertNewEpisodes(Map<int, int> before) {
    if (db.getKv('new_episode_alerts') == '0') return;
    final after = _followedStamps(db);
    if (after == null) return;
    final ids = seriesWithNewEpisodes(before, after);
    if (ids.isEmpty) return;
    final titles = <String>[];
    for (final id in ids) {
      final item = catalog.item(MediaKind.series, id);
      if (item != null) titles.add(item.title);
    }
    if (titles.isEmpty) return;
    if (!(Platform.isMacOS || Platform.isWindows)) return;
    final ar = locale.languageCode == 'ar';
    try {
      final n = LocalNotification(
        title: ar ? 'حلقات جديدة' : 'New episodes',
        body: newEpisodesBody(titles, ar: ar),
      );
      unawaited(n.show());
    } catch (_) {}
  }

  Future<bool> syncTraktWatched({bool force = false}) async {
    final results = await Future.wait([
      trakt.refreshWatched(force: force),
      trakt.refreshPlayback(force: force),
    ]);
    if (results[1]) _importPlaybackMovies();
    if (results.any((ok) => ok)) traktTick.value++;
    return results[0];
  }

  /// Movies paused on another device show up in Continue Watching here.
  /// Episodes need their series details, so they import when opened.
  void _importPlaybackMovies() {
    var changed = false;
    try {
      for (final p in trakt.playback) {
        if (p.isEpisode) continue;
        final item = catalog.itemByTmdb(MediaKind.movie, '${p.tmdb}');
        if (item != null && _importMoviePlayback(item, '${p.tmdb}')) changed = true;
      }
    } catch (_) {}
    if (changed) bumpProgress();
  }

  bool _importMoviePlayback(MediaItem item, String? tmdbId) {
    final p = trakt.moviePlayback(tmdbId);
    if (p == null) return false;
    final key = movieKey(item.id);
    final old = progress.get(key);
    final at = remoteResumePosition(old, progress: p.progress, pausedAt: p.pausedAt, runtimeMs: p.runtimeMs);
    if (at == null) return false;
    progress.save(ProgressEntry(
      key: key, kind: 'movie', itemId: item.id, title: old?.title ?? item.title,
      image: old?.image ?? item.image, ext: old?.ext ?? item.ext,
      positionMs: at.$1, durationMs: at.$2, updatedAt: p.pausedAt,
    ));
    return true;
  }

  /// Silent title-page previews: on by default on desktop, and never when
  /// they would take the only connection from something already playing.
  Future<bool> titlePreviewAllowed() async {
    if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux)) return false;
    if (db.getKv('detail_preview') == '0') return false;
    if (!isPlaying) return true;
    return await maxConnections() >= 2;
  }

  /// My List, mirrored to the Trakt watchlist when Trakt is connected.
  /// Bumps [progressTick] centrally so every surface showing My List
  /// state (home rows, hero, cards) refreshes, whoever toggled it —
  /// callers must not bump again.
  bool toggleMyList(MediaKind kind, int id) {
    final on = catalog.toggleFavorite(kind, id);
    bumpProgress();
    if (trakt.connected && (kind == MediaKind.movie || kind == MediaKind.series)) {
      final item = catalog.item(kind, id);
      if (item != null) {
        unawaited(trakt.setWatchlisted(show: kind == MediaKind.series, tmdb: item.tmdb, title: item.title,
            year: item.year ?? extractYear(item.name), on: on));
      }
    }
    return on;
  }

  /// Refreshes the Trakt watchlist and adds titles that were newly put on it
  /// elsewhere to My List. A title removed here stays removed: only titles
  /// not seen on the watchlist before are added.
  Future<bool> syncTraktWatchlist({bool force = false}) async {
    final ok = await trakt.refreshWatchlist(force: force);
    if (!ok) return false;
    try {
      final remote = trakt.cachedWatchlist();
      final raw = db.getKv('trakt_watchlist_seen');
      final seen = raw == null ? <String>{} : (jsonDecode(raw) as List).map((e) => '$e').toSet();
      var added = false;
      final now = <String>{};
      for (final e in remote) {
        final tmdbId = e['tmdb'] as String?;
        if (tmdbId == null) continue;
        final key = '${e['type']}:$tmdbId';
        now.add(key);
        if (seen.contains(key)) continue;
        final kind = e['type'] == 'show' ? MediaKind.series : MediaKind.movie;
        final item = catalog.itemByTmdb(kind, tmdbId);
        if (item != null && catalog.addFavorite(kind, item.id)) added = true;
      }
      db.setKv('trakt_watchlist_seen', jsonEncode(now.toList()));
      if (added) bumpProgress();
    } catch (_) {}
    traktTick.value++;
    return true;
  }

  /// Match by TMDB ID or an unambiguous exact title and year in Trakt history.
  /// Existing newer local viewing progress is never replaced.
  int importTraktEpisodes(MediaItem show, String? tmdbId, List<EpisodeInfo> episodes, {String? releaseYear}) {
    final id = int.tryParse(tmdbId ?? '');
    final matchedId = id != null && id > 0
        ? '$id'
        : trakt.watchedShowTmdbByTitle(show.title, show.year ?? releaseYear ?? extractYear(show.name));
    final watched = trakt.watchedEpisodeTimes(matchedId);
    var imported = _importEpisodePlayback(show, matchedId, episodes);
    if (watched.isEmpty) return imported;
    for (final e in episodes) {
      final time = watched['${e.season}:${e.number}'];
      if (time == null) continue;
      final old = progress.get(episodeKey(e.id));
      if (!shouldImportTraktWatch(old, time)) continue;
      if (old != null) {
        progress.setWatched(old.key, true);
        imported++;
        continue;
      }
      progress.save(ProgressEntry(
        key: episodeKey(e.id), kind: 'episode', itemId: e.id, seriesId: show.id,
        season: e.season, episode: e.number, title: show.title,
        subtitle: 'S${e.season}:E${e.number}', image: e.image ?? show.image, ext: e.ext,
        positionMs: 1, durationMs: 1, watched: true,
        updatedAt: DateTime.now().millisecondsSinceEpoch,
      ));
      imported++;
    }
    return imported;
  }

  int _importEpisodePlayback(MediaItem show, String? showTmdb, List<EpisodeInfo> episodes) {
    final points = trakt.episodePlayback(showTmdb);
    if (points.isEmpty) return 0;
    var imported = 0;
    for (final e in episodes) {
      final p = points['${e.season}:${e.number}'];
      if (p == null) continue;
      final key = episodeKey(e.id);
      final old = progress.get(key);
      final at = remoteResumePosition(old, progress: p.progress, pausedAt: p.pausedAt, runtimeMs: p.runtimeMs);
      if (at == null) continue;
      progress.save(ProgressEntry(
        key: key, kind: 'episode', itemId: e.id, seriesId: show.id,
        season: e.season, episode: e.number, title: old?.title ?? show.title,
        subtitle: old?.subtitle ?? 'S${e.season}:E${e.number}', image: old?.image ?? e.image ?? show.image,
        ext: old?.ext ?? e.ext, positionMs: at.$1, durationMs: at.$2, updatedAt: p.pausedAt,
      ));
      imported++;
    }
    return imported;
  }

  bool importTraktMovie(MediaItem item, String? tmdbId) {
    final time = trakt.movieWatchedAt(tmdbId);
    if (time == null) return _importMoviePlayback(item, tmdbId);
    final key = movieKey(item.id);
    final old = progress.get(key);
    if (!shouldImportTraktWatch(old, time)) return false;
    if (old != null) {
      progress.setWatched(key, true);
      return true;
    }
    progress.save(ProgressEntry(
      key: key, kind: 'movie', itemId: item.id, title: item.title,
      image: item.image, ext: item.ext, positionMs: 1, durationMs: 1,
      watched: true, updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    return true;
  }

  /// Smart names (clean channel/category names, group qualities).
  void setSmartNames(bool on) {
    SmartNames.enabled = on;
    accounts.global.setKv('smart_names', on ? '1' : '0');
    catalogTick.value++;
    layoutTick.value++;
    notifyListeners();
  }

  /// OpenSubtitles API key (app-wide; empty hides online subtitle search).
  String? get openSubtitlesKey {
    final k = accounts.global.getKv('opensubtitles_key');
    return (k == null || k.trim().isEmpty) ? null : k.trim();
  }

  set openSubtitlesKey(String? v) => accounts.global.setKv('opensubtitles_key', (v ?? '').trim().isEmpty ? null : v!.trim());

  void setLocale(String code) {
    locale = Locale(code);
    accounts.global.setKv('locale', code);
    notifyListeners();
  }

  /// The saved theme id; [Palette.autoId] follows the system's light/dark mode.
  String get themeId => accounts.global.getKv('theme') ?? Palette.sahra.id;

  bool _watchingSystemTheme = false;

  void _applyTheme() {
    Palette.current = Palette.resolve(themeId, WidgetsBinding.instance.platformDispatcher.platformBrightness);
  }

  @override
  void didChangePlatformBrightness() {
    if (themeId != Palette.autoId) return;
    final before = Palette.current;
    _applyTheme();
    if (!identical(before, Palette.current)) notifyListeners();
  }

  void setTheme(String id) {
    accounts.global.setKv('theme', id);
    _applyTheme();
    notifyListeners();
  }

  void bumpProgress() => progressTick.value++;

  /// Runs [use] on every saved playlist's database: the open one for the
  /// active playlist, a short-lived connection for the others.
  T _withPlaylistDbs<T>(T Function(List<(AccountInfo, Db)>) use) {
    final opened = <Db>[];
    final pairs = <(AccountInfo, Db)>[];
    try {
      for (final a in accounts.accounts) {
        if (a.id == activeAccount?.id) {
          pairs.add((a, db));
          continue;
        }
        final path = accounts.dbPath(a.id);
        if (!File(path).existsSync()) continue;
        final d = Db.open(path);
        opened.add(d);
        pairs.add((a, d));
      }
      return use(pairs);
    } finally {
      for (final d in opened) {
        try {
          d.raw.dispose();
        } catch (_) {}
      }
    }
  }

  /// Settings, favourites and progress for every playlist, without
  /// passwords or tokens (see backup.dart).
  Map<String, dynamic> makeBackup() =>
      _withPlaylistDbs((pairs) => buildBackup(global: accounts.global, playlists: pairs));

  /// Restores a backup and applies it at once. Throws [FormatException]
  /// for a file that is not a Sahra backup.
  RestoreReport restoreBackupFile(Map<String, dynamic> json) {
    final report = _withPlaylistDbs((pairs) {
      final byId = {for (final (a, d) in pairs) a.id: d};
      return restoreBackup(json,
          global: accounts.global,
          saved: [for (final (a, _) in pairs) a],
          open: (a) => byId[a.id]!);
    });
    locale = Locale(accounts.global.getKv('locale') ?? locale.languageCode);
    SmartNames.enabled = accounts.global.getKv('smart_names') != '0';
    _applyTheme();
    armReminders(); // restored guide reminders fire in this session too
    catalogTick.value++;
    bumpProgress();
    notifyListeners();
    return report;
  }

  Set<int> _watchedMovieIds = const {};
  int _watchedMovieIdsKey = -1;

  /// Local ids of watched movies (local progress + Trakt), computed once
  /// per progress/Trakt/catalog change so poster cards do a set lookup
  /// instead of a SQL query + Trakt check per card per rebuild.
  Set<int> get watchedMovieIds {
    final key = progressTick.value * 1000000 + traktTick.value * 1000 + catalogTick.value;
    if (_watchedMovieIdsKey == key) return _watchedMovieIds;
    _watchedMovieIdsKey = key;
    final ids = progress.watchedMovieIds();
    final tmdbIds = trakt.watchedMovieTmdbIds.toList();
    // Map Trakt TMDB ids to local item ids in chunks (items.tmdb is text).
    for (var i = 0; i < tmdbIds.length; i += 400) {
      final chunk = tmdbIds.sublist(i, i + 400 > tmdbIds.length ? tmdbIds.length : i + 400);
      final marks = List.filled(chunk.length, '?').join(',');
      for (final r in db.raw.select(
          "SELECT id FROM items WHERE kind = 'movie' AND tmdb IN ($marks)",
          [for (final id in chunk) '$id'])) {
        if (r['id'] is int) ids.add(r['id'] as int);
      }
    }
    return _watchedMovieIds = ids;
  }

  /// Programme reminders (guide bell): there is no OS scheduler in the app,
  /// so a one-shot timer arms for the next reminder's start-minus-lead
  /// (see idle_timers.dart), plus a check on launch/foreground. No timer
  /// exists at all while no reminder is pending. A reminder fires once, up
  /// to 2 minutes before the programme starts; one missed by more than 30
  /// minutes (app was closed) is retired silently instead of notifying
  /// late. Call after toggling a reminder so the arm follows the list.
  void armReminders() {
    _reminderTimer?.cancel();
    _reminderTimer = null;
    if (activeAccount == null) return; // reminders live in a playlist db
    _checkReminders();
    List<Map<String, dynamic>> list;
    try {
      list = prefs.reminders;
    } catch (_) {
      return; // prefs not bound yet
    }
    final delay = nextReminderDelay(list, DateTime.now());
    if (delay != null) _reminderTimer = Timer(delay, armReminders);
  }

  void _checkReminders() {
    List<Map<String, dynamic>> list;
    try {
      list = prefs.reminders;
    } catch (_) {
      return; // prefs not bound yet
    }
    if (list.isEmpty) return;
    final now = DateTime.now();
    var changed = false;
    for (final r in list) {
      if (r['done'] == true) continue;
      final startMs = (r['start'] as num?)?.toInt();
      if (startMs == null) continue;
      final start = DateTime.fromMillisecondsSinceEpoch(startMs);
      if (start.isAfter(now.add(reminderLead))) continue;
      r['done'] = true;
      changed = true;
      if (start.isBefore(now.subtract(const Duration(minutes: 30)))) continue;
      if (!(Platform.isMacOS || Platform.isWindows)) continue;
      final ar = locale.languageCode == 'ar';
      final channel = '${r['channelTitle'] ?? ''}';
      try {
        final n = LocalNotification(
          title: ar ? 'بيبدأ دلوقتي' : 'Starting now',
          body: channel.isEmpty ? '${r['title']}' : '${r['title']} · $channel',
        );
        unawaited(n.show());
      } catch (_) {}
    }
    if (changed) prefs.reminders = list;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) armReminders();
  }
}

/// A search hit from a saved playlist other than the active one.
class PeerResult {
  final AccountInfo account;
  final MediaItem item;
  const PeerResult(this.account, this.item);
}

/// An unfinished title in a saved playlist other than the active one.
class PeerProgress {
  final AccountInfo account;
  final ProgressEntry entry;
  final MediaItem item;
  const PeerProgress(this.account, this.entry, this.item);
}

/// Keeps the first of each title (same kind, title and year), so a show
/// that two other playlists both carry shows up once.
List<T> dedupePeers<T>(Iterable<T> rows, MediaItem Function(T) itemOf) {
  final seen = <String>{};
  return [
    for (final r in rows)
      if (seen.add('${itemOf(r).kind.key}|${itemOf(r).dedupeKey}')) r,
  ];
}

/// Where to play a title from when the active playlist cannot.
class PeerSource {
  final AccountInfo account;
  final String url;
  const PeerSource(this.account, this.url);
}

/// The copy of [title] among [hits]: movies and shows by title + year
/// (a missing year on either side still matches the title), channels by
/// name with quality tags ignored. Null when none is the same title.
MediaItem? sameTitle(Iterable<MediaItem> hits,
    {required MediaKind kind, required String title, String? year, String? tmdb}) {
  if (kind == MediaKind.live) {
    String key(String n) => normalizeForSearch(displayTitle(n));
    final want = key(title);
    if (want.isEmpty) return null;
    final wantFull = _channelFull(title);
    final same = [for (final m in hits) if (m.kind == kind && key(m.name) == want) m];
    if (same.isEmpty) return null;
    // The same full name (country or group tag included) is the channel.
    for (final m in same) {
      if (_channelFull(m.name) == wantFull) return m;
    }
    // Otherwise only an unambiguous name: "UK | MBC 1" and "AR | MBC 1"
    // could be two different channels.
    return {for (final m in same) _channelFull(m.name)}.length == 1 ? same.first : null;
  }
  final want = dedupeKeyOf(title, (year ?? '').isEmpty ? null : year);
  final wantTitle = want.split('|').first;
  if (wantTitle.isEmpty) return null;
  final wantTmdb = (tmdb ?? '').trim();
  final loose = <MediaItem>[];
  for (final m in hits) {
    if (m.kind != kind) continue;
    final theirTmdb = (m.tmdb ?? '').trim();
    if (wantTmdb.isNotEmpty && theirTmdb.isNotEmpty) {
      if (theirTmdb == wantTmdb) return m;
      continue; // a different film or show with the same name
    }
    if (m.dedupeKey == want) return m;
    final parts = m.dedupeKey.split('|');
    final theirYear = parts.length > 1 ? parts[1] : '';
    if (parts.first == wantTitle && (theirYear.isEmpty || (year ?? '').isEmpty)) loose.add(m);
  }
  // With a year missing, a title alone is trusted only when it can mean one
  // release: two years under that name could be a remake.
  final years = {for (final m in loose) m.dedupeKey.split('|').elementAtOrNull(1) ?? ''};
  return loose.isNotEmpty && years.length == 1 ? loose.first : null;
}

final _qualityTag = RegExp(r'\b(uhd|fhd|hd|sd|4k|8k|hevc|h ?26[45]|720p?|1080p?|2160p?|hq|lq)\b');

/// A channel's full name for telling two channels apart: lower case, with
/// quality tags dropped but country and group tags kept.
String _channelFull(String name) =>
    name.toLowerCase().replaceAll(_qualityTag, ' ').replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

/// Hits from the other playlists that are not already in [local]: movies
/// and series by their dedupe key (title + year), channels by name.
/// Within the other playlists, the first playlist's copy wins.
List<PeerResult> onlyElsewhere(Iterable<MediaItem> local, Iterable<PeerResult> others) {
  String key(MediaItem m) =>
      m.kind == MediaKind.live ? 'live|${m.title.toLowerCase().trim()}' : '${m.kind.key}|${m.dedupeKey}';
  final seen = {for (final m in local) key(m)};
  final out = <PeerResult>[];
  for (final r in others) {
    if (seen.add(key(r.item))) out.add(r);
  }
  return out;
}
