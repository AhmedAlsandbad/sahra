import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:local_notifier/local_notifier.dart';

import '../core/db.dart';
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
  final sync = ValueNotifier<SyncState>(const SyncState());

  /// Root navigator, so a reminder can open the player from anywhere.
  final navigatorKey = GlobalKey<NavigatorState>();

  /// In-app banner for a match that is about to start: (title, channelId).
  final matchBanner = ValueNotifier<(String, int)?>(null);
  Timer? _reminderTimer;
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

  /// Called when the user taps a reminder (set by the UI layer).
  void Function(int channelId)? onOpenChannel;

  void startReminders() {
    _reminderTimer?.cancel();
    _reminderTimer = Timer.periodic(const Duration(seconds: 30), (_) => _checkReminders());
    _checkReminders();
  }

  void _checkReminders() {
    final list = prefs.reminders;
    final now = DateTime.now().millisecondsSinceEpoch;
    var changed = false;
    for (final r in list) {
      if (r['done'] == true) continue;
      final start = (r['start'] as num).toInt();
      if (now >= start - const Duration(minutes: 15).inMilliseconds && now < start + const Duration(minutes: 100).inMilliseconds) {
        r['done'] = true;
        changed = true;
        final title = '${r['title']}';
        final ch = (r['channel'] as num).toInt();
        matchBanner.value = (title, ch);
        try {
          final n = LocalNotification(
            title: locale.languageCode == 'ar' ? 'الماتش هيبدأ كمان شوية ⚽' : 'Match starting soon ⚽',
            body: title,
          );
          n.onClick = () => onOpenChannel?.call(ch);
          n.show();
        } catch (_) {}
      }
    }
    if (changed) prefs.reminders = list;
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
      startReminders();
      _scheduleCatalogRefresh();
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
    startReminders();
    _scheduleCatalogRefresh();
  }

  Future<void> logout() async {
    _catalogRefreshTimer?.cancel();
    _reminderTimer?.cancel();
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
