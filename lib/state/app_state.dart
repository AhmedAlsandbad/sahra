import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/db.dart';
import '../core/normalize.dart' show extractYear;
import '../core/smart_names.dart';
import '../core/theme.dart';
import '../data/accounts.dart';
import '../data/catalog_repo.dart';
import '../data/catalog_sync.dart';
import '../data/epg_repo.dart';
import '../data/models.dart';
import '../data/progress_repo.dart';
import '../data/tmdb.dart';
import '../data/trakt.dart';
import '../data/xtream_api.dart';
import '../ui/widgets/cached_image.dart';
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
  Future<void>? _catalogSyncDone;

  /// Menu-bar commands; screens that can handle one listen here.
  final commands = StreamController<AppCommand>.broadcast();

  bool get isPlaying => _activePlayers > 0;

  void playbackStarted() => _activePlayers++;
  void playbackFinished() {
    if (_activePlayers > 0) _activePlayers--;
  }

  void _scheduleCatalogRefresh() {
    _catalogRefreshTimer?.cancel();
    _catalogRefreshTimer = Timer.periodic(const Duration(hours: 1), (_) {
      if (account != null && _activePlayers == 0 && !sync.value.running && catalog.isStale) {
        unawaited(refreshCatalog());
      }
    });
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
    db = d;
    catalog = CatalogRepo(d);
    progress = ProgressRepo(d);
    trakt = TraktService(d);
    tmdb = TmdbService(d, catalog);
    prefs = Prefs(d);
    epg = EpgRepo(d);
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
    if (catalog.isStale || catalog.isEmpty) {
      unawaited(refreshCatalog());
    } else {
      unawaited(backfillDerived(dbPath).then((n) {
        if (n > 0) catalogTick.value++;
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
      while (sync.value.running) {
        await _catalogSyncDone;
        if (account != acc || !identical(db, activatedDb)) return;
      }
      if (account != acc || !identical(db, activatedDb) || !trakt.connected) return;
      unawaited(syncTraktWatched());
      unawaited(syncTraktWatchlist());
    });
  }

  /// Stops background work on the current playlist and closes its players.
  Future<Db?> _deactivate() async {
    _catalogRefreshTimer?.cancel();
    _traktDeferred?.cancel();
    _traktDeferred = null;
    navigatorKey.currentState?.popUntil((r) => r.isFirst);
    // Let the current sync finish before its database goes away.
    await _catalogSyncDone;
    final old = activeAccount == null ? null : db;
    activeAccount = null;
    account = null;
    _api = null;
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
    Timer(const Duration(minutes: 2), () {
      try {
        d.raw.dispose();
      } catch (_) {}
    });
  }

  /// Switches to another saved playlist: closes players, swaps the
  /// database and reloads everything.
  Future<void> switchAccount(String id) async {
    if (activeAccount?.id == id) return;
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
  Future<void> login(Account a, {String? name}) async {
    final api = XtreamApi(a);
    final info = await api.authenticate();
    final added = await accounts.add(a, name: name);
    final old = await _deactivate();
    await _activate(added.id);
    db.setKv('exp_date', '${info['exp_date'] ?? ''}');
    _storeMaxConnections(info);
    _closeLater(old);
    _changed();
  }

  /// Renames a playlist and/or changes its credentials (verified first).
  Future<void> editAccount(AccountInfo info, {Account? credentials}) async {
    if (credentials != null) {
      final res = await XtreamApi(credentials).authenticate();
      info = info.copyWith(server: credentials.server, username: credentials.username);
      await accounts.update(info, password: credentials.password);
      if (activeAccount?.id == info.id) {
        account = credentials;
        _api = XtreamApi(credentials);
        db.setKv('exp_date', '${res['exp_date'] ?? ''}');
        _storeMaxConnections(res);
      }
    } else {
      await accounts.update(info);
    }
    if (activeAccount?.id == info.id) activeAccount = info;
    notifyListeners();
  }

  /// Forgets a playlist and deletes its library, favourites and history.
  /// Removing the active one switches to another playlist, or to sign-in.
  Future<void> removeAccount(String id) async {
    if (activeAccount?.id == id) {
      final old = await _deactivate();
      final next = accounts.accounts.where((a) => a.id != id).firstOrNull;
      if (next == null || !await _activate(next.id)) {
        _bind(accounts.global);
        accounts.activeId = null;
      }
      // Closed now: its file is deleted below.
      try {
        old?.raw.dispose();
      } catch (_) {}
    }
    await accounts.remove(id);
    _changed();
  }

  /// Signs out of the active playlist (removes it, as before).
  Future<void> logout() async {
    final id = activeAccount?.id;
    if (id != null) await removeAccount(id);
  }

  Future<void> refreshCatalog() async {
    final acc = account;
    if (acc == null || sync.value.running) return;
    sync.value = const SyncState(running: true);
    final finished = Completer<void>();
    _catalogSyncDone = finished.future;
    try {
      final before = _followedStamps();
      await runCatalogSync(db.path, acc);
      db.setKv('synced_at', '${DateTime.now().millisecondsSinceEpoch}');
      sync.value = const SyncState();
      if (before != null && account == acc) _alertNewEpisodes(before);
    } catch (e) {
      sync.value = SyncState(error: '$e');
    }
    catalogTick.value++;
    finished.complete();
    _catalogSyncDone = null;
  }

  Map<int, int>? _followedStamps() {
    try {
      return followedSeriesStamps(db);
    } catch (_) {
      return null;
    }
  }

  /// After a library refresh: a system notification for followed series
  /// that got new episodes (Settings > Playback can turn it off).
  void _alertNewEpisodes(Map<int, int> before) {
    if (db.getKv('new_episode_alerts') == '0') return;
    final after = _followedStamps();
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
  bool toggleMyList(MediaKind kind, int id) {
    final on = catalog.toggleFavorite(kind, id);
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

  /// Programme reminders (guide bell): there is no OS scheduler in the app,
  /// so a light in-app timer checks while Sahra runs, plus a check on
  /// launch/foreground. A reminder fires once, up to 2 minutes before the
  /// programme starts; one missed by more than 30 minutes (app was closed)
  /// is retired silently instead of notifying late.
  void armReminders() {
    _reminderTimer?.cancel();
    _checkReminders();
    _reminderTimer = Timer.periodic(const Duration(seconds: 30), (_) => _checkReminders());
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
      if (start.isAfter(now.add(const Duration(minutes: 2)))) continue;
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
    if (state == AppLifecycleState.resumed) _checkReminders();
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
}
