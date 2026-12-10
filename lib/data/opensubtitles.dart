import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// One subtitle file offered by OpenSubtitles.
class SubtitleResult {
  final int fileId;
  final String language; // ISO 639-1, e.g. "ar"
  final String release;
  final int downloads;
  final bool hearingImpaired;
  const SubtitleResult({
    required this.fileId,
    required this.language,
    required this.release,
    this.downloads = 0,
    this.hearingImpaired = false,
  });
}

class OpenSubtitlesException implements Exception {
  final String message;
  OpenSubtitlesException(this.message);
  @override
  String toString() => message;
}

/// Minimal OpenSubtitles REST (v1) client: search and download .srt files.
/// Needs the user's own API key (Settings → Services).
class OpenSubtitles {
  final String apiKey;
  final http.Client _client;
  OpenSubtitles(this.apiKey, [http.Client? client]) : _client = client ?? http.Client();

  static const _base = 'https://api.opensubtitles.com/api/v1';

  Map<String, String> get _headers => {
        'Api-Key': apiKey,
        'User-Agent': 'Sahra v1',
        'Accept': 'application/json',
        'Content-Type': 'application/json',
      };

  /// Searches by TMDB id when known (for an episode: the show's TMDB id
  /// plus season/episode), otherwise by title and year. Results are
  /// ordered by [languages] preference, then by download count.
  Future<List<SubtitleResult>> search({
    String? tmdbId,
    String? query,
    String? year,
    int? season,
    int? episode,
    List<String> languages = const ['ar', 'en'],
  }) async {
    final langs = [...languages]..sort();
    final params = <String, String>{'languages': langs.join(',')};
    final tmdb = int.tryParse(tmdbId ?? '');
    final isEpisode = season != null && episode != null;
    if (tmdb != null && tmdb > 0) {
      params[isEpisode ? 'parent_tmdb_id' : 'tmdb_id'] = '$tmdb';
    } else if (query != null && query.trim().isNotEmpty) {
      params['query'] = query.trim();
      if (year != null && year.isNotEmpty) params['year'] = year;
    } else {
      return const [];
    }
    if (isEpisode) {
      params['season_number'] = '$season';
      params['episode_number'] = '$episode';
    }
    final uri = Uri.parse('$_base/subtitles').replace(queryParameters: params);
    final res = await _client.get(uri, headers: _headers).timeout(const Duration(seconds: 20));
    if (res.statusCode == 401 || res.statusCode == 403) throw OpenSubtitlesException('Invalid API key');
    if (res.statusCode != 200) throw OpenSubtitlesException('HTTP ${res.statusCode}');
    return parseSearch(res.body, languages);
  }

  static List<SubtitleResult> parseSearch(String body, List<String> languages) {
    final json = jsonDecode(body);
    final data = json is Map ? json['data'] : null;
    if (data is! List) return const [];
    final out = <SubtitleResult>[];
    for (final item in data) {
      if (item is! Map) continue;
      final a = item['attributes'];
      if (a is! Map) continue;
      final files = a['files'];
      if (files is! List || files.isEmpty || files.first is! Map) continue;
      final fileId = (files.first as Map)['file_id'];
      if (fileId is! num) continue;
      out.add(SubtitleResult(
        fileId: fileId.toInt(),
        language: '${a['language'] ?? ''}',
        release: '${a['release'] ?? (files.first as Map)['file_name'] ?? ''}',
        downloads: (a['download_count'] as num?)?.toInt() ?? 0,
        hearingImpaired: a['hearing_impaired'] == true,
      ));
    }
    int rank(String lang) {
      final i = languages.indexOf(lang);
      return i < 0 ? languages.length : i;
    }

    out.sort((x, y) {
      final r = rank(x.language).compareTo(rank(y.language));
      return r != 0 ? r : y.downloads.compareTo(x.downloads);
    });
    return out;
  }

  /// Downloads [fileId] into [dir] and returns the saved file.
  Future<File> download(int fileId, String dir) async {
    final res = await _client
        .post(Uri.parse('$_base/download'), headers: _headers, body: jsonEncode({'file_id': fileId}))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode == 406) throw OpenSubtitlesException('Daily download limit reached');
    if (res.statusCode != 200) throw OpenSubtitlesException('HTTP ${res.statusCode}');
    final j = jsonDecode(res.body);
    final link = j is Map ? j['link'] as String? : null;
    if (link == null) throw OpenSubtitlesException('No download link');
    final file = await _client.get(Uri.parse(link)).timeout(const Duration(seconds: 30));
    if (file.statusCode != 200) throw OpenSubtitlesException('HTTP ${file.statusCode}');
    final name = (j['file_name'] as String?)?.replaceAll(RegExp(r'[^\w.\- ]'), '_') ?? '$fileId.srt';
    await Directory(dir).create(recursive: true);
    final out = File(p.join(dir, '${fileId}_$name'));
    await out.writeAsBytes(file.bodyBytes);
    return out;
  }
}
