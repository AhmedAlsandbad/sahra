import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../core/db.dart';
import '../core/normalize.dart';
import '../core/smart_names.dart';
import 'models.dart';

/// One `<programme>` from an XMLTV feed, already mapped to a channel id of
/// the feed (not yet to a Sahra stream id).
class XmltvProgramme {
  final String channel;
  final DateTime start;
  final DateTime stop;
  final String title;
  final String description;
  const XmltvProgramme(this.channel, this.start, this.stop, this.title, this.description);
}

final _attr = RegExp(r'''([\w:-]+)\s*=\s*("([^"]*)"|'([^']*)')''');
final _displayName = RegExp(r'<display-name\b[^>]*>([\s\S]*?)</display-name>');
final _title = RegExp(r'<title\b[^>]*>([\s\S]*?)</title>');
final _desc = RegExp(r'<desc\b[^>]*>([\s\S]*?)</desc>');
final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);');
final _cdata = RegExp(r'<!\[CDATA\[([\s\S]*?)\]\]>');
final _time = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{2}):?(\d{2})?');

String xmlText(String raw) {
  var s = raw.replaceAllMapped(_cdata, (m) => m[1]!);
  s = s.replaceAllMapped(_entity, (m) {
    final e = m[1]!;
    switch (e) {
      case 'amp':
        return '&';
      case 'lt':
        return '<';
      case 'gt':
        return '>';
      case 'quot':
        return '"';
      case 'apos':
        return "'";
    }
    final code = e.startsWith('#x') ? int.tryParse(e.substring(2), radix: 16) : int.tryParse(e.substring(1));
    return code == null || code > 0x10FFFF ? m[0]! : String.fromCharCode(code);
  });
  return s.trim();
}

Map<String, String> _attrs(String tag) => {
      for (final m in _attr.allMatches(tag)) m[1]!: xmlText(m[3] ?? m[4] ?? ''),
    };

/// "20261217133000 +0400" → UTC instant. Missing offset means UTC.
DateTime? parseXmltvTime(String? raw) {
  if (raw == null) return null;
  final m = _time.firstMatch(raw.trim());
  if (m == null) {
    final digits = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?').firstMatch(raw.trim());
    if (digits == null) return null;
    return DateTime.utc(int.parse(digits[1]!), int.parse(digits[2]!), int.parse(digits[3]!), int.parse(digits[4]!),
        int.parse(digits[5]!), int.parse(digits[6] ?? '0'));
  }
  final local = DateTime.utc(
      int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!), int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6] ?? '0'));
  final sign = m[7]!.startsWith('-') ? -1 : 1;
  final offset = Duration(hours: int.parse(m[7]!.substring(1)), minutes: int.parse(m[8] ?? '0')) * sign;
  return local.subtract(offset);
}

/// Streams an XMLTV document and reports channels and programmes as they
/// arrive. [onChannel] gets each channel id with its display names and
/// returns whether its programmes are wanted; programmes of unwanted
/// channels are skipped without being parsed further. Memory stays flat
/// however large the feed is.
Future<void> parseXmltv(
  Stream<String> text, {
  required bool Function(String id, List<String> names) onChannel,
  required void Function(XmltvProgramme p) onProgramme,
}) async {
  final wanted = <String, bool>{};
  var buf = '';
  void drain({bool last = false}) {
    var pos = 0;
    while (true) {
      final ch = buf.indexOf('<channel', pos);
      final pr = buf.indexOf('<programme', pos);
      if (ch < 0 && pr < 0) {
        // Keep a small tail in case a tag name is split across chunks.
        pos = buf.length > 16 ? buf.length - 16 : 0;
        break;
      }
      final isChannel = pr < 0 || (ch >= 0 && ch < pr);
      final open = isChannel ? ch : pr;
      final closeTag = isChannel ? '</channel>' : '</programme>';
      final headEnd = buf.indexOf('>', open);
      if (headEnd < 0) {
        pos = open;
        break;
      }
      final selfClosing = buf.codeUnitAt(headEnd - 1) == 0x2F; // '/'
      final end = selfClosing ? headEnd + 1 : buf.indexOf(closeTag, headEnd);
      if (end < 0) {
        pos = open;
        break;
      }
      final head = buf.substring(open, headEnd + 1);
      final body = selfClosing ? '' : buf.substring(headEnd + 1, end);
      pos = selfClosing ? end : end + closeTag.length;
      final a = _attrs(head);
      if (isChannel) {
        final id = a['id'];
        if (id == null || id.isEmpty) continue;
        final names = [for (final m in _displayName.allMatches(body)) xmlText(m[1]!)]..removeWhere((n) => n.isEmpty);
        wanted[id] = onChannel(id, names);
      } else {
        final id = a['channel'];
        if (id == null || wanted[id] != true) continue;
        final start = parseXmltvTime(a['start']);
        final stop = parseXmltvTime(a['stop']);
        if (start == null || stop == null || !stop.isAfter(start)) continue;
        final t = _title.firstMatch(body);
        final title = t == null ? '' : xmlText(t[1]!);
        if (title.isEmpty) continue;
        final d = _desc.firstMatch(body);
        onProgramme(XmltvProgramme(id, start, stop, title, d == null ? '' : xmlText(d[1]!)));
      }
    }
    buf = last ? '' : buf.substring(pos);
  }

  await for (final chunk in text) {
    buf += chunk;
    drain();
  }
  drain(last: true);
}

/// Maps feed channels to Sahra's live channels: first by the panel's own
/// `epg_channel_id`, then by cleaned name ("AR | MBC 1 HD" ≈ "MBC 1").
class XmltvMatcher {
  final Map<String, List<int>> _byEpgId = {};
  final Map<String, List<int>> _byName = {};
  final Map<String, List<int>> _byLooseName = {};
  final Map<int, String> _full = {};

  static final _quality = RegExp(r'\b(uhd|fhd|hd|sd|4k|8k|hevc|h ?26[45]|720p?|1080p?|2160p?|hq|lq)\b');

  /// Lower case, quality tags dropped, country and group tags kept: tells
  /// "UK | MBC 1" from "AR | MBC 1" where the group key can't.
  static String fullKey(String name) => name
      .toLowerCase()
      .replaceAll(_quality, ' ')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  // Some panels end channel names with a one-letter server tag
  // ("SHAHID SPORT 1 M", "Thmanayh 1 F"); the loose key drops it.
  static final _tailTag = RegExp(r'\s+[a-z]$');
  static String _loose(String key) => key.replaceFirst(_tailTag, '');

  XmltvMatcher(Iterable<({int id, String name, String? epgId})> channels) {
    for (final c in channels) {
      final e = c.epgId?.trim().toLowerCase();
      if (e != null && e.isNotEmpty) (_byEpgId[e] ??= []).add(c.id);
      final n = channelGroupKey(c.name);
      if (n.isEmpty) continue;
      _full[c.id] = fullKey(c.name);
      (_byName[n] ??= []).add(c.id);
      (_byLooseName[_loose(n)] ??= []).add(c.id);
    }
  }

  List<int> match(String feedId, List<String> names) {
    final byId = _byEpgId[feedId.trim().toLowerCase()];
    if (byId != null) return byId;
    final out = <int>{};
    for (final n in [feedId, ...names]) {
      final hit = _byName[channelGroupKey(n)];
      if (hit != null) out.addAll(hit);
    }
    if (out.isNotEmpty) return _unambiguous(out, [feedId, ...names]);
    for (final n in [feedId, ...names]) {
      final key = channelGroupKey(n);
      final hit = _byLooseName[key] ?? _byLooseName[_loose(key)];
      if (hit != null) out.addAll(hit);
    }
    return _unambiguous(out, [feedId, ...names]);
  }

  /// A name match that lands on two different channels (same name, other
  /// country tag) keeps only the ones whose full name the feed spells out;
  /// if the feed doesn't, it fills neither rather than guess.
  List<int> _unambiguous(Set<int> ids, List<String> names) {
    if ({for (final id in ids) _full[id]}.length <= 1) return ids.toList();
    final wanted = {for (final n in names) fullKey(n)};
    return [for (final id in ids) if (wanted.contains(_full[id])) id];
  }
}

Stream<List<int>> _gunzipIfNeeded(Stream<List<int>> bytes) async* {
  final it = StreamIterator(bytes);
  // The gzip magic is two bytes, and the first chunk can hold just one.
  final head = <int>[];
  while (head.length < 2 && await it.moveNext()) {
    head.addAll(it.current);
  }
  if (head.isEmpty) return;
  Stream<List<int>> all() async* {
    yield head;
    while (await it.moveNext()) {
      yield it.current;
    }
  }

  final gz = head.length >= 2 && head[0] == 0x1f && head[1] == 0x8b;
  yield* gz ? all().transform(gzip.decoder) : all();
}

Stream<String> _decode(Stream<List<int>> bytes) =>
    _gunzipIfNeeded(bytes).transform(const Utf8Decoder(allowMalformed: true));

/// Download limit: feeds of big panels run to a few hundred megabytes.
const _maxBytes = 600 * 1024 * 1024;

Stream<List<int>> _download(HttpClient client, Uri url) async* {
  final req = await client.getUrl(url).timeout(const Duration(seconds: 30));
  req.headers.set(HttpHeaders.userAgentHeader, 'Sahra/1.0');
  final res = await req.close().timeout(const Duration(seconds: 60));
  if (res.statusCode != 200) {
    await res.drain<void>();
    throw HttpException('HTTP ${res.statusCode}');
  }
  var total = 0;
  await for (final c in res.timeout(const Duration(seconds: 60))) {
    total += c.length;
    if (total > _maxBytes) break;
    yield c;
  }
}

/// The panel's own XMLTV address for [account].
Uri providerXmltvUrl(Account account) => Uri.parse('${account.base}/xmltv.php')
    .replace(queryParameters: {'username': account.username, 'password': account.password});

const xmltvUrlKey = 'xmltv_url';
const _xmltvFetchedKey = 'xmltv_fetched_at';
const _xmltvFetchedForKey = 'xmltv_fetched_for';
const xmltvMaxAge = Duration(hours: 12);

/// Fills guide data for live channels the per-channel API left empty, from
/// the panel's XMLTV feed and the playlist's extra XMLTV address (if set).
/// Channels that already have listings keep them. Returns how many
/// channels got listings. Skips when it ran within [xmltvMaxAge] unless
/// [force].
Future<int> fillFromXmltv(Db db, Account account, {bool force = false, HttpClient? client}) async {
  final extra = db.getKv(xmltvUrlKey)?.trim() ?? '';
  // A new extra address is a new source: don't wait out the old one's timer.
  final last = db.getKv(_xmltvFetchedForKey) == extra ? int.tryParse(db.getKv(_xmltvFetchedKey) ?? '') : null;
  final now = DateTime.now();
  if (!force && last != null && now.millisecondsSinceEpoch - last < xmltvMaxAge.inMilliseconds) return 0;

  final rows = db.raw.select("SELECT id, name, epg FROM items WHERE kind = 'live'");
  if (rows.isEmpty) return 0;
  final earliest = now.subtract(const Duration(days: 1));
  final latest = now.add(const Duration(days: 8));
  // Channels with listings for both today and tomorrow (the two days the
  // guide shows) are covered. One programme somewhere in the week isn't.
  Set<int> within(DateTime a, DateTime b) => {
        for (final r in db.raw.select('SELECT DISTINCT stream_id FROM epg WHERE stop > ? AND start < ?',
            [a.millisecondsSinceEpoch, b.millisecondsSinceEpoch]))
          r['stream_id'] as int,
      };
  final day1 = now.add(const Duration(days: 1)), day2 = now.add(const Duration(days: 2));
  final hadRows = within(now, latest);
  final covered = within(now, day1).intersection(within(day1, day2));
  final matcher = XmltvMatcher([
    for (final r in rows)
      if (!covered.contains(r['id'] as int))
        (id: r['id'] as int, name: r['name'] as String, epgId: r['epg'] as String?),
  ]);

  final targets = <String, List<int>>{};
  final found = <int, Map<int, XmltvProgramme>>{};
  final urls = <Uri>[
    providerXmltvUrl(account),
    if (Uri.tryParse(db.getKv(xmltvUrlKey)?.trim() ?? '') case final u?
        when u.hasScheme && (u.scheme == 'http' || u.scheme == 'https'))
      u,
  ];
  var reached = false;
  final http = client ?? HttpClient();
  http.connectionTimeout = const Duration(seconds: 20);
  try {
    for (final url in urls) {
      try {
        await parseXmltv(
          _decode(_download(http, url)),
          onChannel: (id, names) {
            // Channels a first feed already filled stay eligible: a second
            // feed may only add programmes at times the first left empty.
            final ids = matcher.match(id, names).toList();
            if (ids.isEmpty) return false;
            targets[id] = ids;
            return true;
          },
          onProgramme: (p) {
            if (!p.stop.isAfter(earliest) || !p.start.isBefore(latest)) return;
            for (final s in targets[p.channel] ?? const <int>[]) {
              final progs = found[s] ??= {};
              final start = p.start.millisecondsSinceEpoch;
              if (progs.containsKey(start) ||
                  progs.values.any((q) => q.start.isBefore(p.stop) && p.start.isBefore(q.stop))) {
                continue; // the earlier feed already covers this time
              }
              progs[start] = p;
            }
          },
        );
        reached = true;
      } catch (_) {
        // A feed that fails or isn't XMLTV adds nothing; try the next one.
      }
      targets.clear();
    }
  } finally {
    if (client == null) http.close(force: true);
  }

  if (found.isNotEmpty) {
    db.raw.execute('BEGIN');
    try {
      final del = db.raw.prepare('DELETE FROM epg WHERE stream_id = ?');
      final ins = db.raw
          .prepare('INSERT OR REPLACE INTO epg(stream_id, start, stop, title, descr, norm) VALUES(?, ?, ?, ?, ?, ?)');
      // A channel that already has some listings only gets the gaps filled.
      final add = db.raw.prepare('INSERT OR IGNORE INTO epg(stream_id, start, stop, title, descr, norm) '
          'SELECT ?1, ?2, ?3, ?4, ?5, ?6 WHERE NOT EXISTS '
          '(SELECT 1 FROM epg WHERE stream_id = ?1 AND stop > ?2 AND start < ?3)');
      final mark = db.raw.prepare('INSERT OR REPLACE INTO epg_fetch(stream_id, fetched_at) VALUES(?, ?)');
      for (final MapEntry(key: id, value: progs) in found.entries) {
        final keep = hadRows.contains(id);
        if (!keep) del.execute([id]);
        for (final p in progs.values) {
          final d = p.description;
          (keep ? add : ins).execute([
            id,
            p.start.millisecondsSinceEpoch,
            p.stop.millisecondsSinceEpoch,
            p.title,
            d.isEmpty ? null : (d.length > 600 ? d.substring(0, 600) : d),
            normalizeForSearch(p.title),
          ]);
        }
        mark.execute([id, now.millisecondsSinceEpoch]);
      }
      del.dispose();
      ins.dispose();
      add.dispose();
      mark.dispose();
      db.raw.execute('COMMIT');
    } catch (_) {
      db.raw.execute('ROLLBACK');
      rethrow;
    }
  }
  // Only a run that reached a feed starts the 12-hour wait; after a failed
  // download the next guide visit tries again.
  if (reached) {
    db.setKv(_xmltvFetchedKey, '${now.millisecondsSinceEpoch}');
    db.setKv(_xmltvFetchedForKey, extra);
  }
  return found.length;
}

/// [fillFromXmltv] on a background isolate.
Future<int> fillFromXmltvInBackground(String dbPath, Account account, {bool force = false}) => Isolate.run(() async {
      final db = Db.open(dbPath);
      try {
        return await fillFromXmltv(db, account, force: force);
      } finally {
        db.raw.dispose();
      }
    });

/// [_decode] for tests: bytes (gzip or plain, in any chunking) to text.
Stream<String> decodeXmltvBytes(Stream<List<int>> bytes) => _decode(bytes);
