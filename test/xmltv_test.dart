import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/xmltv.dart';

Stream<String> chunks(String s, int size) async* {
  for (var i = 0; i < s.length; i += size) {
    yield s.substring(i, i + size > s.length ? s.length : i + size);
  }
}

const feed = '''<?xml version="1.0" encoding="UTF-8"?>
<tv generator-info-name="x">
  <channel id="shahid.sport1"><display-name lang="en">SHAHID SPORT 1</display-name><icon src="x.png"/></channel>
  <channel id="mbc1.ae"><display-name>MBC 1</display-name><display-name lang="ar">إم بي سي 1</display-name></channel>
  <channel id="other"><display-name>Other</display-name></channel>
  <programme start="20261217130000 +0400" stop="20261217143000 +0400" channel="shahid.sport1">
    <title lang="ar">الدوري &amp; الكأس</title><desc>Match &#1605; day</desc>
  </programme>
  <programme start="20261217143000 +0400" stop="20261217160000 +0400" channel="mbc1.ae"><title><![CDATA[News <live>]]></title></programme>
  <programme start="20261217143000 +0400" stop="20261217160000 +0400" channel="other"><title>Skip</title></programme>
</tv>''';

void main() {
  test('parses times with offsets', () {
    expect(parseXmltvTime('20261217130000 +0400'), DateTime.utc(2026, 12, 17, 9));
    expect(parseXmltvTime('20261217130000'), DateTime.utc(2026, 12, 17, 13));
    expect(parseXmltvTime('20261217130000 -0130'), DateTime.utc(2026, 12, 17, 14, 30));
    expect(parseXmltvTime('bad'), isNull);
  });

  test('decodes entities and CDATA', () {
    expect(xmlText('a &amp; b &lt;c&gt; &#x41;&#66;'), 'a & b <c> AB');
    expect(xmlText('<![CDATA[x < y]]>'), 'x < y');
  });

  for (final size in [7, 64, 100000]) {
    test('streams channels and wanted programmes (chunk $size)', () async {
      final channels = <String, List<String>>{};
      final progs = [];
      await parseXmltv(chunks(feed, size), onChannel: (id, names) {
        channels[id] = names;
        return id != 'other';
      }, onProgramme: progs.add);
      expect(channels.keys, ['shahid.sport1', 'mbc1.ae', 'other']);
      expect(channels['mbc1.ae'], ['MBC 1', 'إم بي سي 1']);
      expect(progs.map((p) => p.title), ['الدوري & الكأس', 'News <live>']);
      expect(progs.first.description, 'Match م day');
      expect(progs.first.start, DateTime.utc(2026, 12, 17, 9));
    });
  }

  test('matches by epg id first, then by cleaned name', () {
    final m = XmltvMatcher([
      (id: 1, name: 'SHAHID SPORT 1 M', epgId: null),
      (id: 2, name: 'AR | MBC 1 HD', epgId: ''),
      (id: 3, name: 'Something', epgId: 'MBC1.ae'),
      (id: 4, name: 'SHAHID SPORT 1 HD', epgId: null),
    ]);
    expect(m.match('mbc1.ae', ['MBC 1']), [3]);
    expect(m.match('x', ['MBC 1']), [2]);
    expect(m.match('shahid.sport1', ['SHAHID SPORT 1']), [4]);
    expect(m.match('sport2', ['SHAHID SPORT 2']), isEmpty);
    final loose = XmltvMatcher([(id: 9, name: 'SHAHID SPORT 1 M', epgId: null)]);
    expect(loose.match('shahid.sport1', ['SHAHID SPORT 1']), [9]);
    expect(loose.match('x', ['Shahid Sport 1 HD']), [9]);
    expect(m.match('nope', ['Nothing']), isEmpty);
  });

  test('fills empty channels from a gzip XMLTV feed and keeps covered ones', () async {
    final dir = await Directory.systemTemp.createTemp('xmltv');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final now = DateTime.now().toUtc();
    String t(DateTime d) =>
        '${d.year}${'${d.month}'.padLeft(2, '0')}${'${d.day}'.padLeft(2, '0')}'
        '${'${d.hour}'.padLeft(2, '0')}${'${d.minute}'.padLeft(2, '0')}00 +0000';
    final live = '<tv><channel id="s1"><display-name>SHAHID SPORT 1</display-name></channel>'
        '<channel id="kept"><display-name>Kept</display-name></channel>'
        '<programme start="${t(now)}" stop="${t(now.add(const Duration(hours: 1)))}" channel="s1"><title>Game</title></programme>'
        '<programme start="${t(now)}" stop="${t(now.add(const Duration(hours: 1)))}" channel="kept"><title>Nope</title></programme></tv>';
    String? path;
    server.listen((req) {
      path = req.uri.path;
      req.response.add(gzip.encode(utf8.encode(live)));
      req.response.close();
    });
    final db = Db.open('${dir.path}/a.db');
    try {
      db.raw.execute("INSERT INTO items(kind, id, name) VALUES('live', 1, 'SHAHID SPORT 1 M'), ('live', 2, 'Kept')");
      final ms = now.millisecondsSinceEpoch;
      db.raw.execute("INSERT INTO epg(stream_id, start, stop, title, norm) VALUES(2, ?, ?, 'Own', 'own')",
          [ms, ms + 3600000]);
      final acc = Account(server: 'http://127.0.0.1:${server.port}', username: 'u', password: 'p');
      // "Kept" has today only, so the feed may fill its gaps (2 channels
      // touched), but its own programme is never replaced.
      expect(await fillFromXmltv(db, acc), 2);
      expect(path, '/xmltv.php');
      final rows = db.raw.select('SELECT stream_id, title FROM epg ORDER BY stream_id');
      expect([for (final r in rows) '${r['stream_id']}:${r['title']}'], ['1:Game', '2:Own']);
      // Throttled for 12 hours unless forced.
      expect(await fillFromXmltv(db, acc), 0);
    } finally {
      db.raw.dispose();
      await server.close(force: true);
      await dir.delete(recursive: true);
    }
  });
}
