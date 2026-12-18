import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:http/http.dart' as http;
import 'models.dart';

import '../core/db.dart';
import '../core/json_isolate.dart';
import '../core/normalize.dart';

/// A paused resume point from Trakt. [tmdb] is the movie's TMDB id, or the
/// show's for an episode.
class TraktPlayback {
  final int tmdb;
  final int? season;
  final int? episode;
  final double progress; // 0-100
  final int pausedAt; // epoch ms
  final int? runtimeMs;

  const TraktPlayback({required this.tmdb, this.season, this.episode, required this.progress,
      required this.pausedAt, this.runtimeMs});

  bool get isEpisode => season != null;
}

class DeviceCode {
  final String deviceCode;
  final String userCode;
  final String verificationUrl;
  final int expiresIn;
  final int interval;

  DeviceCode(this.deviceCode, this.userCode, this.verificationUrl, this.expiresIn, this.interval);
}

/// What we are scrobbling: a movie, or an episode of a show.
class ScrobbleTarget {
  final Map<String, dynamic>? movie;
  final Map<String, dynamic>? show;
  final int? season;
  final int? number;

  const ScrobbleTarget.movie(this.movie)
      : show = null,
        season = null,
        number = null;

  const ScrobbleTarget.episode(this.show, this.season, this.number) : movie = null;

  Map<String, dynamic> body(double progress) => movie != null
      ? {'movie': movie, 'progress': progress}
      : {
          'show': show,
          'episode': {'season': season, 'number': number},
          'progress': progress,
        };
}

/// Trakt integration: device-code login, token refresh and scrobbling.
/// Every call is best-effort; failures never interrupt playback.
class TraktService {
  final Db db;
  final http.Client _client;

  TraktService(this.db, [http.Client? client]) : _client = client ?? http.Client();

  static const _base = 'https://api.trakt.tv';
  static const _legacyRedirect = 'http://localhost';
  static const pkceRedirect = 'http://127.0.0.1:43877/callback';
  Future<bool>? _refreshInFlight;
  Future<bool>? _watchedInFlight;
  Future<bool>? _watchlistInFlight;
  int _accountGeneration = 0;
  Map<String, dynamic>? _watchedSnapshot;
  Map<String, dynamic>? _movieIndexSnapshot;
  final Map<int, int> _movieWatchIndex = {};
  // Show rows by TMDB id (a show can appear more than once) and unambiguous
  // title lookup: 'normalizedTitle|year' -> TMDB ids. Built once per
  // snapshot alongside the movie index so per-title lookups never rescan
  // (and re-normalize) every watched show.
  final Map<int, List<Map>> _showRowsByTmdb = {};
  final Map<String, Set<int>> _showIdsByTitleYear = {};

  /// Client ID built into release builds (repo secret TRAKT_CLIENT_ID).
  static const builtInClientId = String.fromEnvironment('TRAKT_CLIENT_ID');
  static bool get hasBuiltIn => builtInClientId.isNotEmpty;

  /// The user's own Trakt app wins; otherwise the built-in one.
  String? get clientId {
    final own = db.getKv('trakt_client_id');
    if ((own ?? '').isNotEmpty) return own;
    return hasBuiltIn ? builtInClientId : null;
  }

  bool get usingOwnApp => (db.getKv('trakt_client_id') ?? '').isNotEmpty;
  String? get clientSecret => db.getKv('trakt_client_secret');
  bool get configured => (clientId ?? '').isNotEmpty;
  bool get connected => configured && db.getKv('trakt_access') != null;
  String? get username => db.getKv('trakt_user');

  void setClientId(String id) {
    disconnect();
    db.setKv('trakt_client_id', id.trim());
    db.setKv('trakt_client_secret', null);
  }

  void disconnect() {
    _accountGeneration++;
    _watchedSnapshot = null;
    _movieIndexSnapshot = null;
    _movieWatchIndex.clear();
    _showRowsByTmdb.clear();
    _showIdsByTitleYear.clear();
    _playback = null;
    for (final k in ['trakt_access', 'trakt_refresh', 'trakt_expires', 'trakt_user', 'trakt_watched_snapshot', 'trakt_watched_at',
        'trakt_playback', 'trakt_playback_at', 'trakt_watchlist', 'trakt_watchlist_at',
        'trakt_watchlist_seen']) {
      db.setKv(k, null);
    }
  }

  void forgetCredentials() {
    disconnect();
    db.setKv('trakt_client_id', null);
    db.setKv('trakt_client_secret', null);
  }

  Map<String, String> _headers({bool auth = false}) => {
        'Content-Type': 'application/json',
        'trakt-api-version': '2',
        'trakt-api-key': clientId ?? '',
        'User-Agent': 'Sahra/0.1',
        if (auth) 'Authorization': 'Bearer ${db.getKv('trakt_access')}',
      };

  Future<http.Response> _post(String path, Map<String, dynamic> body, {bool auth = false}) =>
      _client
          .post(Uri.parse('$_base$path'), headers: _headers(auth: auth), body: jsonEncode(body))
          .timeout(const Duration(seconds: 20));

  Future<http.Response> _getReq(String path, {bool auth = false}) => _client
      .get(Uri.parse('$_base$path'), headers: _headers(auth: auth))
      .timeout(const Duration(seconds: 20));

  // Development-app PKCE: listen only on the local device and validate state.
  Future<bool> authorizePkce({required bool Function() cancelled}) async {
    final id = clientId;
    if (id == null || id.isEmpty) return false;
    final random = Random.secure();
    String token(int length) => base64Url.encode(
      List<int>.generate(length, (_) => random.nextInt(256)),
    ).replaceAll('=', '');
    final verifier = token(48);
    final state = token(24);
    final challenge = base64Url.encode(sha256.convert(utf8.encode(verifier)).bytes).replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 43877);
    final result = Completer<String?>();
    final timer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (cancelled() && !result.isCompleted) result.complete(null);
    });
    final subscription = server.listen((request) async {
      final params = request.uri.queryParameters;
      if (request.uri.path != '/callback' || params['state'] != state) {
        request.response.statusCode = HttpStatus.badRequest;
        request.response.write('Invalid authorization response.');
        await request.response.close();
        return;
      }
      final code = params['code'];
      request.response.headers.contentType = ContentType.html;
      request.response.write(code == null
          ? '<h2>Authorization was not completed. You can return to Sahra.</h2>'
          : '<h2>You can return to Sahra.</h2>');
      await request.response.close();
      if (!result.isCompleted) result.complete(code);
    });
    try {
      final url = Uri.https('auth.trakt.tv', '/oauth/authorize', {
        'response_type': 'code', 'client_id': id, 'redirect_uri': pkceRedirect,
        'state': state, 'code_challenge': challenge, 'code_challenge_method': 'S256',
      });
      // On iPhone an outside browser suspends Sahra, so the local callback
      // server can't answer; an in-app Safari sheet keeps it running.
      final inApp = Platform.isIOS;
      if (!await launchUrl(url, mode: inApp ? LaunchMode.inAppBrowserView : LaunchMode.externalApplication)) {
        throw Exception('Could not open browser');
      }
      final code = await result.future.timeout(const Duration(minutes: 5), onTimeout: () => null);
      if (inApp) unawaited(closeInAppWebView().catchError((_) {}));
      if (code == null || cancelled()) return false;
      final response = await _post('/oauth/token', {
        'code': code, 'client_id': id, 'redirect_uri': pkceRedirect,
        'grant_type': 'authorization_code', 'code_verifier': verifier,
      });
      if (cancelled()) return false;
      if (response.statusCode != 200) throw Exception('Trakt HTTP ${response.statusCode}');
      _saveTokens(jsonDecode(response.body) as Map<String, dynamic>);
      await _fetchUser();
      return true;
    } finally {
      timer.cancel();
      await subscription.cancel();
      await server.close(force: true);
    }
  }

  // ---------- device auth ----------

  Future<DeviceCode> requestDeviceCode() async {
    final r = await _post('/oauth/device/code', {'client_id': clientId});
    if (r.statusCode != 200) throw Exception('Trakt HTTP ${r.statusCode}');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return DeviceCode(
      j['device_code'] as String,
      j['user_code'] as String,
      (j['verification_url'] as String?) ?? 'https://trakt.tv/activate',
      (j['expires_in'] as num?)?.toInt() ?? 600,
      (j['interval'] as num?)?.toInt() ?? 5,
    );
  }

  /// Polls until the user approves, denies, or the code expires.
  Future<bool> pollForToken(DeviceCode dc, {required bool Function() cancelled}) async {
    var interval = dc.interval;
    final deadline = DateTime.now().add(Duration(seconds: dc.expiresIn));
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(Duration(seconds: interval));
      if (cancelled()) return false;
      http.Response r;
      try {
        r = await _post('/oauth/device/token', {
          'code': dc.deviceCode,
          'client_id': clientId,
          'client_secret': clientSecret,
        });
      } catch (_) {
        continue;
      }
      switch (r.statusCode) {
        case 200:
          _saveTokens(jsonDecode(r.body) as Map<String, dynamic>);
          await _fetchUser();
          return true;
        case 400: // pending
          continue;
        case 429: // slow down
          interval += 1;
          continue;
        default: // 404 invalid, 409 used, 410 expired, 418 denied
          return false;
      }
    }
    return false;
  }

  void _saveTokens(Map<String, dynamic> j) {
    final created = (j['created_at'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final expiresIn = (j['expires_in'] as num?)?.toInt() ?? 86400;
    db.setKv('trakt_access', j['access_token'] as String);
    db.setKv('trakt_refresh', j['refresh_token'] as String?);
    db.setKv('trakt_expires', '${created + expiresIn}');
  }

  Future<void> _fetchUser() async {
    try {
      final r = await _getReq('/users/settings', auth: true);
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        final user = j['user'] as Map<String, dynamic>?;
        db.setKv('trakt_user', (user?['username'] ?? user?['name'])?.toString());
      }
    } catch (_) {}
  }

  Future<bool> _refresh() {
    final pending = _refreshInFlight;
    if (pending != null) return pending;
    final next = _refreshOnce();
    _refreshInFlight = next;
    next.whenComplete(() {
      if (identical(_refreshInFlight, next)) _refreshInFlight = null;
    }).ignore();
    return next;
  }

  Future<bool> _refreshOnce() async {
    final refresh = db.getKv('trakt_refresh');
    if (refresh == null) return false;
    try {
      final r = await _post('/oauth/token', {
        'refresh_token': refresh,
        'client_id': clientId,
        if ((clientSecret ?? '').isNotEmpty) 'client_secret': clientSecret,
        'redirect_uri': (clientSecret ?? '').isEmpty ? pkceRedirect : _legacyRedirect,
        'grant_type': 'refresh_token',
      });
      if (r.statusCode == 200) {
        _saveTokens(jsonDecode(r.body) as Map<String, dynamic>);
        return true;
      }
      if (r.statusCode == 400) {
        try {
          final error = jsonDecode(r.body) as Map<String, dynamic>;
          if (error['error'] == 'invalid_grant') disconnect();
        } catch (_) {}
      }
    } catch (_) {}
    return false;
  }

  Future<void> _ensureFresh() async {
    final exp = int.tryParse(db.getKv('trakt_expires') ?? '') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (now > exp - 86400) await _refresh();
  }

  // ---------- watchlist & ratings ----------

  /// Fetches the user's Trakt watchlist (movies + shows), newest first, and
  /// caches it for the home row. Returns false on any failure. At most every
  /// 30 minutes unless [force]; concurrent callers share one fetch, like
  /// [refreshWatched] and [refreshPlayback].
  Future<bool> refreshWatchlist({bool force = false}) {
    if (!connected) return Future.value(false);
    final pending = _watchlistInFlight;
    if (pending != null) return pending;
    final at = int.tryParse(db.getKv('trakt_watchlist_at') ?? '') ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < const Duration(minutes: 30).inMilliseconds &&
        db.getKv('trakt_watchlist') != null) return Future.value(true);
    final task = _refreshWatchlistOnce();
    _watchlistInFlight = task;
    task.whenComplete(() {
      if (identical(_watchlistInFlight, task)) _watchlistInFlight = null;
    }).ignore();
    return task;
  }

  Future<bool> _refreshWatchlistOnce() async {
    final generation = _accountGeneration;
    try {
      await _ensureFresh();
      final res = await Future.wait([
        _getReq('/sync/watchlist/movies', auth: true),
        _getReq('/sync/watchlist/shows', auth: true),
      ]);
      if (generation != _accountGeneration || !connected ||
          res.any((r) => r.statusCode != 200)) return false;
      final list = [
        ...parseWatchlist(res[0].body, 'movie'),
        ...parseWatchlist(res[1].body, 'show'),
      ]..sort((a, b) => '${b['listed_at']}'.compareTo('${a['listed_at']}'));
      db.setKv('trakt_watchlist', jsonEncode(list));
      db.setKv('trakt_watchlist_at', '${DateTime.now().millisecondsSinceEpoch}');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Entries of a `/sync/watchlist/{movies|shows}` response as
  /// `{type, title, year, tmdb, listed_at}` maps.
  static List<Map<String, dynamic>> parseWatchlist(String body, String type) {
    final out = <Map<String, dynamic>>[];
    final json = jsonDecode(body);
    if (json is! List) return out;
    for (final e in json) {
      if (e is! Map) continue;
      final o = e[type];
      if (o is! Map) continue;
      final ids = o['ids'];
      out.add({
        'type': type,
        'title': '${o['title'] ?? ''}',
        'year': o['year'] == null ? null : '${o['year']}',
        'tmdb': ids is Map && ids['tmdb'] != null ? '${ids['tmdb']}' : null,
        'listed_at': '${e['listed_at'] ?? ''}',
      });
    }
    return out;
  }

  List<Map<String, dynamic>> cachedWatchlist() {
    final raw = db.getKv('trakt_watchlist');
    if (raw == null) return const [];
    try {
      return (jsonDecode(raw) as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
    } catch (_) {
      return const [];
    }
  }

  bool get watchlistStale {
    final at = int.tryParse(db.getKv('trakt_watchlist_at') ?? '') ?? 0;
    return DateTime.now().millisecondsSinceEpoch - at > const Duration(minutes: 30).inMilliseconds;
  }

  /// Rates a movie or show on Trakt (1–10).
  Future<bool> rate({required bool show, String? tmdb, required String title, String? year, required int rating}) async {
    if (!connected || rating < 1 || rating > 10) return false;
    try {
      await _ensureFresh();
      final type = show ? 'show' : 'movie';
      final ids = await _resolve(type, 'rate:$type:$title:${year ?? ''}', tmdb, title, year);
      if (ids == null) return false;
      final r = await _post('/sync/ratings', {
        show ? 'shows' : 'movies': [
          {...ids, 'rating': rating}
        ],
      }, auth: true);
      return r.statusCode == 201 || r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  // ---------- id resolution ----------

  Future<Map<String, dynamic>?> _searchIds(String type, String title, String? year) async {
    final q = cleanTitle(title);
    if (q.isEmpty) return null;
    final yearParam = year != null ? '&years=$year' : '';
    try {
      final r = await _getReq(
          '/search/$type?query=${Uri.encodeQueryComponent(q)}$yearParam&limit=1');
      if (r.statusCode != 200) return null;
      final list = jsonDecode(r.body) as List;
      if (list.isEmpty) return null;
      final obj = (list.first as Map)[type] as Map?;
      final ids = obj?['ids'];
      return ids is Map ? {'ids': Map<String, dynamic>.from(ids)} : null;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _resolve(
      String type, String cacheKey, String? tmdb, String title, String? year) async {
    final tmdbId = int.tryParse(tmdb ?? '');
    if (tmdbId != null && tmdbId > 0) {
      return {
        'ids': {'tmdb': tmdbId}
      };
    }
    final cached = db.getKv('trakt_map:$cacheKey');
    if (cached != null) {
      return cached == 'none' ? null : Map<String, dynamic>.from(jsonDecode(cached) as Map);
    }
    final found = await _searchIds(type, title, year);
    db.setKv('trakt_map:$cacheKey', found == null ? 'none' : jsonEncode(found));
    return found;
  }

  Future<ScrobbleTarget?> movieTarget(
      {required int vodId, String? tmdb, required String title, String? year}) async {
    if (!connected) return null;
    final m = await _resolve('movie', 'movie:$vodId', tmdb, title, year);
    return m == null ? null : ScrobbleTarget.movie(m);
  }

  Future<ScrobbleTarget?> episodeTarget({
    required int seriesId,
    String? showTmdb,
    required String showTitle,
    String? year,
    required int season,
    required int number,
  }) async {
    if (!connected) return null;
    final s = await _resolve('show', 'show:$seriesId', showTmdb, showTitle, year);
    return s == null ? null : ScrobbleTarget.episode(s, season, number);
  }


  // A watched snapshot is only committed after both requests succeed.
  Future<bool> refreshWatched({bool force = false}) {
    if (!connected) return Future.value(false);
    final pending = _watchedInFlight;
    if (pending != null) return pending;
    final at = int.tryParse(db.getKv('trakt_watched_at') ?? '') ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < const Duration(hours: 6).inMilliseconds &&
        db.hasKv('trakt_watched_snapshot')) {
      // Decode the cached snapshot off the UI thread now, so the first
      // synchronous watchedSnapshot access doesn't pay for it in a frame.
      return _warmWatchedSnapshot().then((_) => true);
    }
    final task = _refreshWatchedOnce();
    _watchedInFlight = task;
    task.whenComplete(() {
      if (identical(_watchedInFlight, task)) _watchedInFlight = null;
    }).ignore();
    return task;
  }

  Future<bool> _refreshWatchedOnce() async {
    final generation = _accountGeneration;
    try {
      await _ensureFresh();
      Future<http.Response> get(String type) async {
        var result = await _getReq('/sync/watched/$type', auth: true);
        if (result.statusCode == 401 && await _refresh()) {
          result = await _getReq('/sync/watched/$type', auth: true);
        }
        return result;
      }
      final responses = await Future.wait([get('movies'), get('shows')]);
      if (generation != _accountGeneration || !connected ||
          responses.any((r) => r.statusCode != 200)) return false;
      final movies = await decodeJsonAsync(responses[0].body);
      final shows = await decodeJsonAsync(responses[1].body);
      if (movies is! List || shows is! List) return false;
      final snapshot = <String, dynamic>{'movies': movies, 'shows': shows};
      final encoded = await encodeJsonAsync(snapshot);
      if (generation != _accountGeneration || !connected) return false;
      db.setKv('trakt_watched_snapshot', encoded);
      db.setKv('trakt_watched_at', '${DateTime.now().millisecondsSinceEpoch}');
      _watchedSnapshot = snapshot;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _warmWatchedSnapshot() async {
    if (_watchedSnapshot != null || !connected) return;
    final generation = _accountGeneration;
    final raw = db.getKv('trakt_watched_snapshot');
    if (raw == null) return;
    try {
      final parsed =
          Map<String, dynamic>.from(await decodeJsonAsync(raw) as Map);
      if (generation == _accountGeneration && connected) {
        _watchedSnapshot ??= parsed;
      }
    } catch (_) {}
  }

  Map<String, dynamic>? get watchedSnapshot {
    if (!connected) return null;
    if (_watchedSnapshot != null) return _watchedSnapshot;
    final raw = db.getKv('trakt_watched_snapshot');
    if (raw == null) return null;
    try {
      return _watchedSnapshot = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  /// Builds the movie/show lookup indexes once per snapshot identity.
  void _ensureWatchIndexes(Map<String, dynamic> snapshot) {
    if (identical(_movieIndexSnapshot, snapshot)) return;
    _movieWatchIndex.clear();
    _showRowsByTmdb.clear();
    _showIdsByTitleYear.clear();
    final movies = snapshot['movies'];
    if (movies is List) {
      for (final row in movies.whereType<Map>()) {
        final movie = row['movie'];
        final ids = movie is Map ? movie['ids'] : null;
        final movieId = ids is Map ? toInt(ids['tmdb']) : null;
        if (movieId != null && movieId > 0) {
          _movieWatchIndex[movieId] =
              DateTime.tryParse('${row['last_watched_at'] ?? ''}')?.millisecondsSinceEpoch ?? 0;
        }
      }
    }
    final shows = snapshot['shows'];
    if (shows is List) {
      for (final row in shows.whereType<Map>()) {
        final show = row['show'];
        if (show is! Map) continue;
        final ids = show['ids'];
        final id = ids is Map ? toInt(ids['tmdb']) : null;
        if (id == null || id <= 0) continue;
        (_showRowsByTmdb[id] ??= []).add(row);
        final year = toInt(show['year']);
        final title = show['title'];
        if (year != null && title is String) {
          final normalized = normalizeForSearch(displayTitle(title));
          if (normalized.isNotEmpty) {
            (_showIdsByTitleYear['$normalized|$year'] ??= {}).add(id);
          }
        }
      }
    }
    _movieIndexSnapshot = snapshot;
  }

  int? movieWatchedAt(String? tmdb) {
    final id = int.tryParse(tmdb ?? '');
    if (id == null || id <= 0) return null;
    final snapshot = watchedSnapshot;
    if (snapshot == null) return null;
    _ensureWatchIndexes(snapshot);
    return _movieWatchIndex[id];
  }

  /// TMDB ids of every watched movie, for batch badge lookups.
  Set<int> get watchedMovieTmdbIds {
    final snapshot = watchedSnapshot;
    if (snapshot == null) return const {};
    _ensureWatchIndexes(snapshot);
    return _movieWatchIndex.keys.toSet();
  }

  bool movieWatched(String? tmdb) => movieWatchedAt(tmdb) != null;

  /// Match only an unambiguous watched show with the same title and year.
  /// This is a fallback for providers that omit the TMDB identifier.
  String? watchedShowTmdbByTitle(String title, String? year) {
    final expectedYear = int.tryParse(year ?? '');
    final normalized = normalizeForSearch(displayTitle(title));
    if (expectedYear == null || expectedYear < 1900 || normalized.isEmpty) return null;
    final snapshot = watchedSnapshot;
    if (snapshot == null) return null;
    _ensureWatchIndexes(snapshot);
    final ids = _showIdsByTitleYear['$normalized|$expectedYear'];
    if (ids == null || ids.length != 1) return null;
    return ids.single.toString();
  }

  Map<String, int> watchedEpisodeTimes(String? tmdb) {
    final id = int.tryParse(tmdb ?? '');
    if (id == null || id <= 0) return const {};
    final snapshot = watchedSnapshot;
    if (snapshot == null) return const {};
    _ensureWatchIndexes(snapshot);
    final rows = _showRowsByTmdb[id];
    if (rows == null) return const {};
    final result = <String, int>{};
    for (final row in rows) {
      if (row['seasons'] is! List) continue;
      final reset = DateTime.tryParse('${row['reset_at'] ?? ''}');
      for (final season in (row['seasons'] as List).whereType<Map>()) {
        final number = toInt(season['number']);
        if (number == null || season['episodes'] is! List) continue;
        for (final episode in (season['episodes'] as List).whereType<Map>()) {
          final n = toInt(episode['number']);
          final watched = DateTime.tryParse('${episode['last_watched_at'] ?? ''}');
          if (n != null && (reset == null || (watched != null && !watched.isBefore(reset)))) {
            result['$number:$n'] = watched?.millisecondsSinceEpoch ?? 0;
          }
        }
      }
    }
    return result;
  }

  Set<String> watchedEpisodes(String? tmdb) => watchedEpisodeTimes(tmdb).keys.toSet();

  // ---------- playback (resume points) ----------

  Future<bool>? _playbackInFlight;
  List<TraktPlayback>? _playback;

  /// Fetches paused playback (resume points saved by any device that
  /// scrobbles to this Trakt account) and caches it. At most every 10 minutes
  /// unless [force].
  Future<bool> refreshPlayback({bool force = false}) {
    if (!connected) return Future.value(false);
    final pending = _playbackInFlight;
    if (pending != null) return pending;
    final at = int.tryParse(db.getKv('trakt_playback_at') ?? '') ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < const Duration(minutes: 10).inMilliseconds &&
        db.hasKv('trakt_playback')) return Future.value(true);
    final task = _refreshPlaybackOnce();
    _playbackInFlight = task;
    task.whenComplete(() {
      if (identical(_playbackInFlight, task)) _playbackInFlight = null;
    }).ignore();
    return task;
  }

  Future<bool> _refreshPlaybackOnce() async {
    final generation = _accountGeneration;
    try {
      await _ensureFresh();
      var r = await _getReq('/sync/playback?extended=full', auth: true);
      if (r.statusCode == 401 && await _refresh()) {
        r = await _getReq('/sync/playback?extended=full', auth: true);
      }
      if (generation != _accountGeneration || !connected || r.statusCode != 200) return false;
      if (jsonDecode(r.body) is! List) return false;
      db.setKv('trakt_playback', r.body);
      db.setKv('trakt_playback_at', '${DateTime.now().millisecondsSinceEpoch}');
      _playback = parsePlayback(r.body);
      return true;
    } catch (_) {
      return false;
    }
  }

  List<TraktPlayback> get playback {
    if (!connected) return const [];
    final cached = _playback;
    if (cached != null) return cached;
    final raw = db.getKv('trakt_playback');
    return _playback = raw == null ? const [] : parsePlayback(raw);
  }

  /// Parses a `/sync/playback` response; skips rows without a TMDB id.
  static List<TraktPlayback> parsePlayback(String body) {
    final out = <TraktPlayback>[];
    dynamic json;
    try {
      json = jsonDecode(body);
    } catch (_) {
      return out;
    }
    if (json is! List) return out;
    for (final row in json.whereType<Map>()) {
      final progress = row['progress'];
      final pausedAt = DateTime.tryParse('${row['paused_at'] ?? ''}')?.millisecondsSinceEpoch;
      if (progress is! num || pausedAt == null) continue;
      int? runtimeMs(dynamic o) {
        final m = o is Map ? toInt(o['runtime']) : null;
        return m != null && m > 0 ? m * 60000 : null;
      }
      int? tmdbOf(dynamic o) {
        final ids = o is Map ? o['ids'] : null;
        final id = ids is Map ? toInt(ids['tmdb']) : null;
        return id != null && id > 0 ? id : null;
      }
      if (row['type'] == 'movie') {
        final id = tmdbOf(row['movie']);
        if (id == null) continue;
        out.add(TraktPlayback(tmdb: id, progress: progress.toDouble(), pausedAt: pausedAt,
            runtimeMs: runtimeMs(row['movie'])));
      } else if (row['type'] == 'episode') {
        final id = tmdbOf(row['show']);
        final ep = row['episode'];
        final season = ep is Map ? toInt(ep['season']) : null;
        final number = ep is Map ? toInt(ep['number']) : null;
        if (id == null || season == null || number == null) continue;
        out.add(TraktPlayback(tmdb: id, season: season, episode: number, progress: progress.toDouble(),
            pausedAt: pausedAt, runtimeMs: runtimeMs(ep) ?? runtimeMs(row['show'])));
      }
    }
    return out;
  }

  TraktPlayback? moviePlayback(String? tmdb) {
    final id = int.tryParse(tmdb ?? '');
    if (id == null || id <= 0) return null;
    TraktPlayback? best;
    for (final p in playback) {
      if (p.isEpisode || p.tmdb != id) continue;
      if (best == null || p.pausedAt > best.pausedAt) best = p;
    }
    return best;
  }

  /// Resume points of one show, keyed `season:episode`.
  Map<String, TraktPlayback> episodePlayback(String? showTmdb) {
    final id = int.tryParse(showTmdb ?? '');
    if (id == null || id <= 0) return const {};
    final out = <String, TraktPlayback>{};
    for (final p in playback) {
      if (!p.isEpisode || p.tmdb != id) continue;
      final key = '${p.season}:${p.episode}';
      final old = out[key];
      if (old == null || p.pausedAt > old.pausedAt) out[key] = p;
    }
    return out;
  }

  /// Adds or removes a movie/show on the Trakt watchlist (mirrors My List).
  Future<bool> setWatchlisted({required bool show, String? tmdb, required String title, String? year,
      required bool on}) async {
    if (!connected) return false;
    try {
      await _ensureFresh();
      final type = show ? 'show' : 'movie';
      final ids = await _resolve(type, 'list:$type:$title:${year ?? ''}', tmdb, title, year);
      if (ids == null) return false;
      final path = on ? '/sync/watchlist' : '/sync/watchlist/remove';
      final body = {show ? 'shows' : 'movies': [ids]};
      var r = await _post(path, body, auth: true);
      if (r.statusCode == 401 && await _refresh()) r = await _post(path, body, auth: true);
      final ok = r.statusCode == 200 || r.statusCode == 201;
      if (ok) db.setKv('trakt_watchlist_at', '0');
      return ok;
    } catch (_) {
      return false;
    }
  }

  // ---------- scrobble ----------

  /// action: start | pause | stop. progress: 0-100.
  Future<void> scrobble(String action, ScrobbleTarget target, double progress) async {
    if (!connected) return;
    final body = target.body(double.parse(progress.clamp(0, 100).toStringAsFixed(2)));
    try {
      await _ensureFresh();
      var r = await _post('/scrobble/$action', body, auth: true);
      if (r.statusCode == 401 && await _refresh()) {
        r = await _post('/scrobble/$action', body, auth: true);
      }
    } catch (_) {}
  }
}
