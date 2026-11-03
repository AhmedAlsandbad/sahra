import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/db.dart';
import '../core/normalize.dart' show extractYear;
import '../core/theme.dart';
import '../data/catalog_repo.dart';
import '../data/catalog_sync.dart';
import '../data/epg_repo.dart';
import '../data/models.dart';
import '../data/progress_repo.dart';
import '../data/tmdb.dart';
import '../data/trakt.dart';
import '../data/xtream_api.dart';
import '../ui/widgets/cached_image.dart';
import 'prefs.dart';

class SyncState {
  final bool running;
  final String? error;
  const SyncState({this.running = false, this.error});
}

/// App-wide state. `notifyListeners` only fires for account / locale changes;
/// high-frequency signals use dedicated [ValueNotifier]s.
class AppState extends ChangeNotifier {
  AppState._();
  static final AppState instance = AppState._();

  late final Db db;
  late final CatalogRepo catalog;
  late final ProgressRepo progress;
  late final TraktService trakt;
  late final TmdbService tmdb;
  late final Prefs prefs;
  late final EpgRepo epg;

  /// Bumped when home layout / hidden sections change.
  final layoutTick = ValueNotifier<int>(0);

  Account? account;
  XtreamApi? _api;
  Locale locale = const Locale('ar');

  final catalogTick = ValueNotifier<int>(0);
  final progressTick = ValueNotifier<int>(0);
  final traktTick = ValueNotifier<int>(0);
  final sync = ValueNotifier<SyncState>(const SyncState());

  /// Root navigator, so a reminder can open the player from anywhere.
  final navigatorKey = GlobalKey<NavigatorState>();

  Timer? _catalogRefreshTimer;
  int _activePlayers = 0;
  Future<void>? _catalogSyncDone;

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

  Future<void> init() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    final dbPath = p.join(dir.path, 'sahra.db');
    try {
      db = Db.open(dbPath);
    } catch (_) {
      // Corrupted database: keep a copy aside and start fresh instead of crashing.
      final f = File(dbPath);
      if (f.existsSync()) f.renameSync('$dbPath.broken-${DateTime.now().millisecondsSinceEpoch}');
      for (final ext in ['-wal', '-shm']) {
        final side = File('$dbPath$ext');
        if (side.existsSync()) side.deleteSync();
      }
      db = Db.open(dbPath);
    }
    await DiskCachedImage.init(p.join(dir.path, 'images'));
    catalog = CatalogRepo(db);
    progress = ProgressRepo(db);
    trakt = TraktService(db);
    tmdb = TmdbService(db, catalog);
    prefs = Prefs(db);
    epg = EpgRepo(db);

    locale = Locale(db.getKv('locale') ?? 'ar');
    Palette.current = Palette.byId(db.getKv('theme'));
    final acc = db.getKv('account');
    if (acc != null) {
      account = Account.fromJson(jsonDecode(acc) as Map<String, dynamic>);
      _api = XtreamApi(account!);
      if (catalog.isStale || catalog.isEmpty) {
        unawaited(refreshCatalog());
      } else {
        unawaited(backfillDerived(dbPath).then((n) {
          if (n > 0) catalogTick.value++;
        }, onError: (_) {}));
      }
      _scheduleCatalogRefresh();
      if (trakt.connected) unawaited(syncTraktWatched());
    }
  }

  Future<void> login(Account a) async {
    final api = XtreamApi(a);
    final info = await api.authenticate();
    account = a;
    _api = api;
    db.setKv('account', a.encode());
    db.setKv('exp_date', '${info['exp_date'] ?? ''}');
    notifyListeners();
    unawaited(refreshCatalog());
    _scheduleCatalogRefresh();
    if (trakt.connected) unawaited(syncTraktWatched());
  }

  Future<void> logout() async {
    _catalogRefreshTimer?.cancel();
    // Let the current sync finish before clearing the old account's catalog.
    await _catalogSyncDone;
    db.setKv('account', null);
    db.setKv('synced_at', null);
    catalog.clearAll();
    account = null;
    _api = null;
    catalogTick.value++;
    progressTick.value++;
    notifyListeners();
  }

  Future<void> refreshCatalog() async {
    final acc = account;
    if (acc == null || sync.value.running) return;
    sync.value = const SyncState(running: true);
    final finished = Completer<void>();
    _catalogSyncDone = finished.future;
    try {
      await runCatalogSync(db.path, acc);
      db.setKv('synced_at', '${DateTime.now().millisecondsSinceEpoch}');
      sync.value = const SyncState();
    } catch (e) {
      sync.value = SyncState(error: '$e');
    }
    catalogTick.value++;
    finished.complete();
    _catalogSyncDone = null;
  }

  Future<bool> syncTraktWatched({bool force = false}) async {
    final ok = await trakt.refreshWatched(force: force);
    if (ok) traktTick.value++;
    return ok;
  }

  /// Match by TMDB ID or an unambiguous exact title and year in Trakt history.
  /// Existing newer local viewing progress is never replaced.
  int importTraktEpisodes(MediaItem show, String? tmdbId, List<EpisodeInfo> episodes, {String? releaseYear}) {
    final id = int.tryParse(tmdbId ?? '');
    final matchedId = id != null && id > 0
        ? '$id'
        : trakt.watchedShowTmdbByTitle(show.title, show.year ?? releaseYear ?? extractYear(show.name));
    final watched = trakt.watchedEpisodeTimes(matchedId);
    if (watched.isEmpty) return 0;
    var imported = 0;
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

  bool importTraktMovie(MediaItem item, String? tmdbId) {
    final time = trakt.movieWatchedAt(tmdbId);
    if (time == null) return false;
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

  void setLocale(String code) {
    locale = Locale(code);
    db.setKv('locale', code);
    notifyListeners();
  }

  void setTheme(String id) {
    Palette.current = Palette.byId(id);
    db.setKv('theme', id);
    notifyListeners();
  }

  void bumpProgress() => progressTick.value++;
}
