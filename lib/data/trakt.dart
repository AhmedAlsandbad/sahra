import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:http/http.dart' as http;

import '../core/db.dart';
import '../core/normalize.dart';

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
  final http.Client _client = http.Client();

  TraktService(this.db);

  static const _base = 'https://api.trakt.tv';
  static const _legacyRedirect = 'http://localhost';
  static const pkceRedirect = 'http://127.0.0.1:43877/callback';
  Future<bool>? _refreshInFlight;

  String? get clientId => db.getKv('trakt_client_id');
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
    for (final k in ['trakt_access', 'trakt_refresh', 'trakt_expires', 'trakt_user']) {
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
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw Exception('Could not open browser');
      }
      final code = await result.future.timeout(const Duration(minutes: 5), onTimeout: () => null);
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
