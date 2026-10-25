import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';

class XtreamException implements Exception {
  final String message;
  XtreamException(this.message);
  @override
  String toString() => message;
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

  Future<dynamic> _get(Map<String, String> query,
      {Duration timeout = const Duration(seconds: 90)}) async {
    final res = await _client.get(_uri(query), headers: _headers).timeout(timeout);
    if (res.statusCode != 200) {
      throw XtreamException('HTTP ${res.statusCode}');
    }
    final body = utf8.decode(res.bodyBytes, allowMalformed: true).trim();
    if (body.isEmpty) return null;
    return jsonDecode(body);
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

  Future<List<dynamic>> list(String action) async {
    final j = await _get({'action': action});
    if (j is List) return j;
    if (j is Map) return j.values.toList();
    return const [];
  }

  Future<Map<String, dynamic>> vodInfo(int id) async {
    final j = await _get({'action': 'get_vod_info', 'vod_id': '$id'},
        timeout: const Duration(seconds: 30));
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> seriesInfo(int id) async {
    final j = await _get({'action': 'get_series_info', 'series_id': '$id'},
        timeout: const Duration(seconds: 30));
    return j is Map ? Map<String, dynamic>.from(j) : <String, dynamic>{};
  }

  String get _cred =>
      '${Uri.encodeComponent(account.username)}/${Uri.encodeComponent(account.password)}';

  String liveUrl(int id) => '${account.base}/live/$_cred/$id.ts';
  String movieUrl(int id, String ext) => '${account.base}/movie/$_cred/$id.$ext';
  String episodeUrl(int id, String ext) => '${account.base}/series/$_cred/$id.$ext';
}
