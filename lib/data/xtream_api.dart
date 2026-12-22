import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/json_isolate.dart';
import 'models.dart';

class EpgEntry {
  final String title;
  final DateTime start;
  final DateTime end;
  final String description;
  const EpgEntry(this.title, this.start, this.end, this.description);

  bool isNow(DateTime t) => !t.isBefore(start) && t.isBefore(end);
}

class XtreamException implements Exception {
  final String message;
  XtreamException(this.message);
  @override
  String toString() => message;
}

/// Safe, actionable categories that never expose provider URLs or credentials.
enum SeriesLoadFailure { timeout, network, invalidResponse, server, unknown }

SeriesLoadFailure classifySeriesLoadFailure(Object error) {
  if (error is TimeoutException) return SeriesLoadFailure.timeout;
  if (error is SocketException || error is http.ClientException) return SeriesLoadFailure.network;
  if (error is FormatException) return SeriesLoadFailure.invalidResponse;
  if (error is XtreamException) {
    return error.message.startsWith('HTTP ')
        ? SeriesLoadFailure.server
        : SeriesLoadFailure.invalidResponse;
  }
  return SeriesLoadFailure.unknown;
}

/// Minimal Xtream Codes `player_api.php` client.
class XtreamApi {
  final Account account;
  final http.Client _client;

  XtreamApi(this.account, [http.Client? client]) : _client = client ?? http.Client();

  static const _headers = {'User-Agent': 'Sahra/0.1', 'Accept': 'application/json'};

  Uri _uri(Map<String, String> extra) =>
      Uri.parse('${account.base}/player_api.php').replace(queryParameters: {
        'username': account.username,
        'password': account.password,
        ...extra,
      });

  Future<Uint8List> _getBytes(Map<String, String> query,
      {Duration timeout = const Duration(seconds: 90)}) async {
    final res = await _client.get(_uri(query), headers: _headers).timeout(timeout);
    if (res.statusCode != 200) {
      throw XtreamException('HTTP ${res.statusCode}');
    }
    return res.bodyBytes;
  }

  Future<dynamic> _get(Map<String, String> query,
      {Duration timeout = const Duration(seconds: 90)}) async {
    // Decode straight from the response bytes (no intermediate String and
    // trimmed copy); large responses decode off the calling isolate.
    // Empty / whitespace-only bodies yield null, as before.
    return decodeJsonBytesAsync(await _getBytes(query, timeout: timeout));
  }

  /// Validates credentials. Returns the `user_info` map.
  Future<Map<String, dynamic>> authenticate() async {
    final j = await _get(const {}, timeout: const Duration(seconds: 25));
    if (j is! Map || j['user_info'] is! Map) {
      throw XtreamException('Invalid server response');
    }
    final info = Map<String, dynamic>.from(j['user_info'] as Map);
    if ('${info['auth']}' != '1') {
      throw XtreamException('Invalid username or password');
    }
    return info;
  }

  Future<List<dynamic>> list(String action) async => (await listHashed(action)).list;

  /// Like [list], plus the SHA-256 of the raw response body, so callers can
  /// skip reprocessing a section the provider returned byte-for-byte.
  Future<({List<dynamic> list, String hash})> listHashed(String action) async {
    final bytes = await _getBytes({'action': action});
    final hash = sha256.convert(bytes).toString();
    final j = await decodeJsonBytesAsync(bytes);
    if (j is List) return (list: j, hash: hash);
    if (j is Map && j.values.every((value) => value is Map)) {
      return (list: j.values.toList(), hash: hash);
    }
    throw XtreamException('Invalid provider response for $action');
  }

  Future<Map<String, dynamic>> vodInfo(int id) async {
    final j = await _get({'action': 'get_vod_info', 'vod_id': '$id'},
        timeout: const Duration(seconds: 30));
    // A non-map body (null, a list, an error string) is a panel hiccup,
    // not "this movie has no info": throw so it is never cached. An
    // empty map is a confirmed-empty answer and is negative-cached
    // briefly by CatalogRepo.details.
    if (j is! Map) throw XtreamException('Invalid movie response from provider');
    return Map<String, dynamic>.from(j);
  }

  Future<Map<String, dynamic>> seriesInfo(int id) async {
    final j = await _get({'action': 'get_series_info', 'series_id': '$id'},
        timeout: const Duration(seconds: 30));
    if (j is! Map) throw XtreamException('Invalid series response from provider');
    final result = Map<String, dynamic>.from(j);
    final episodes = result['episodes'];
    if (episodes is String) {
      try {
        result['episodes'] = await decodeJsonAsync(episodes);
      } on FormatException {
        throw XtreamException('Invalid episode data from provider');
      }
    }
    if (result['episodes'] is! Map && result['episodes'] is! List) {
      throw XtreamException('Invalid series response from provider');
    }
    return result;
  }

  // Short-EPG cache: zapping back and forth refetched the same channel's
  // now/next every time, competing with the stream start. 5-minute TTL
  // matches the player's refresh cadence. The cache lives on the API
  // instance, and AppState builds a fresh XtreamApi per account
  // activation, so an account switch invalidates it by construction.
  final Map<(int, int), (List<EpgEntry>, DateTime)> _shortEpgCache = {};
  final Map<(int, int), Future<List<EpgEntry>>> _shortEpgInFlight = {};
  static const _shortEpgTtl = Duration(minutes: 5);

  /// Now / next programmes for a live channel (titles are base64 on most panels).
  Future<List<EpgEntry>> shortEpg(int streamId, {int limit = 4, bool force = false}) async {
    final key = (streamId, limit);
    if (!force) {
      final hit = _shortEpgCache[key];
      if (hit != null && DateTime.now().difference(hit.$2) < _shortEpgTtl) return hit.$1;
      final pending = _shortEpgInFlight[key];
      if (pending != null) return pending;
    }
    final fetch = _fetchShortEpg(streamId, limit, key);
    _shortEpgInFlight[key] = fetch;
    try {
      return await fetch;
    } finally {
      if (identical(_shortEpgInFlight[key], fetch)) _shortEpgInFlight.remove(key);
    }
  }

  Future<List<EpgEntry>> _fetchShortEpg(int streamId, int limit, (int, int) key) async {
    final j = await _get({'action': 'get_short_epg', 'stream_id': '$streamId', 'limit': '$limit'},
        timeout: const Duration(seconds: 12));
    final list = j is Map ? j['epg_listings'] : null;
    if (list is! List) return const [];
    final out = <EpgEntry>[];
    for (final e in list.whereType<Map>()) {
      final start = toInt(e['start_timestamp']);
      final end = toInt(e['stop_timestamp']);
      if (start == null || end == null) continue;
      out.add(EpgEntry(
        _b64(toStr(e['title']) ?? ''),
        DateTime.fromMillisecondsSinceEpoch(start * 1000),
        DateTime.fromMillisecondsSinceEpoch(end * 1000),
        _b64(toStr(e['description']) ?? ''),
      ));
    }
    out.sort((a, b) => a.start.compareTo(b.start));
    // Only cache real listings: an empty answer may be a transient panel
    // hiccup, and caching it would blank the banner/guide for 5 minutes.
    if (out.isNotEmpty) {
      _shortEpgCache.remove(key);
      _shortEpgCache[key] = (out, DateTime.now());
      while (_shortEpgCache.length > 256) {
        _shortEpgCache.remove(_shortEpgCache.keys.first);
      }
    }
    return out;
  }

  /// Full EPG for one channel (all days the panel keeps).
  Future<List<EpgEntry>> fullEpg(int streamId) async {
    final j = await _get({'action': 'get_simple_data_table', 'stream_id': '$streamId'},
        timeout: const Duration(seconds: 20));
    final list = j is Map ? j['epg_listings'] : null;
    if (list is! List) return const [];
    final out = <EpgEntry>[];
    for (final e in list.whereType<Map>()) {
      final start = toInt(e['start_timestamp']);
      final end = toInt(e['stop_timestamp']);
      if (start == null || end == null || end <= start) continue;
      out.add(EpgEntry(
        _b64(toStr(e['title']) ?? ''),
        DateTime.fromMillisecondsSinceEpoch(start * 1000),
        DateTime.fromMillisecondsSinceEpoch(end * 1000),
        _b64(toStr(e['description']) ?? ''),
      ));
    }
    return out;
  }

  static String _b64(String s) {
    if (s.isEmpty) return s;
    try {
      return utf8.decode(base64.decode(base64.normalize(s)), allowMalformed: true).trim();
    } catch (_) {
      return s;
    }
  }

  String get _cred =>
      '${Uri.encodeComponent(account.username)}/${Uri.encodeComponent(account.password)}';

  String liveUrl(int id) => '${account.base}/live/$_cred/$id.ts';
  String movieUrl(int id, String ext) => '${account.base}/movie/$_cred/$id.$ext';
  String episodeUrl(int id, String ext) => '${account.base}/series/$_cred/$id.$ext';
}

/// How many streams the account allows at once, from Xtream `user_info`.
/// Unknown or unparsable values count as one.
int parseMaxConnections(Map<String, dynamic> info) {
  final n = int.tryParse('${info['max_connections'] ?? ''}'.trim());
  return n == null || n < 1 ? 1 : n;
}
