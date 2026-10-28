import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:flutter/foundation.dart';

import '../core/db.dart';
import '../core/normalize.dart';
import 'matches.dart';

class ExternalFixture {
  final int id;
  final String home;
  final String away;
  final String league;
  final String country;
  final String? homeLogo;
  final String? awayLogo;
  final DateTime start;
  final String status;

  const ExternalFixture({
    required this.id, required this.home, required this.away, required this.league,
    required this.start, required this.status, this.country = '', this.homeLogo, this.awayLogo,
  });

  bool get timeKnown => status != 'TBD';

  Map<String, dynamic> toJson() => {
    'id': id, 'home': home, 'away': away, 'league': league, 'country': country,
    'homeLogo': homeLogo, 'awayLogo': awayLogo, 'start': start.toUtc().toIso8601String(),
    'status': status,
  };

  factory ExternalFixture.fromJson(Map<String, dynamic> json) => ExternalFixture(
    id: json['id'] as int, home: json['home'] as String, away: json['away'] as String,
    league: json['league'] as String, country: json['country'] as String? ?? '', homeLogo: json['homeLogo'] as String?,
    awayLogo: json['awayLogo'] as String?, start: DateTime.parse(json['start'] as String).toLocal(),
    status: json['status'] as String,
  );
}

class FootballFixtures {
  final Db db;
  final http.Client? client;
  FootballFixtures(this.db, {this.client});

  static const _teamNames = [
    'al ahly', 'real madrid', 'egypt', 'manchester city', 'arsenal',
    'manchester united', 'barcelona',
  ];

  static bool _wanted(String home, String away, String league, String country) {
    final names = '${normalizeForSearch(home)} ${normalizeForSearch(away)}';
    if (_teamNames.any(names.contains)) return true;
    final l = normalizeForSearch(league);
    final c = normalizeForSearch(country);
    if ((l == 'premier league' || l == 'english premier league') && c == 'england') return true;
    if ((l == 'la liga' || l == 'primera division') && c == 'spain') return true;
    return l == 'champions league' || l == 'uefa champions league' ||
        l == 'europa league' || l == 'uefa europa league';
  }

  List<ExternalFixture> cached() {
    try {
      final raw = db.getKv('football_fixtures_cache');
      if (raw == null) return [];
      final data = jsonDecode(raw) as List;
      return data.map((e) => ExternalFixture.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<ExternalFixture>> load({bool force = false}) async {
    final key = db.getKv('football_api_key') ?? '';
    if (key.isEmpty) return [];
    final savedAt = int.tryParse(db.getKv('football_fixtures_at') ?? '') ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - savedAt < const Duration(hours: 6).inMilliseconds) {
      return cached();
    }

    final network = client ?? http.Client();
    final utc = DateTime.now().toUtc();
    final firstDay = DateTime.utc(utc.year, utc.month, utc.day);
    try {
      final pages = await Future.wait(List.generate(8, (index) async {
        final day = firstDay.add(Duration(days: index)).toIso8601String().substring(0, 10);
        final url = Uri.https('v3.football.api-sports.io', '/fixtures', {'date': day});
        final response = await network.get(url, headers: {'x-apisports-key': key}).timeout(const Duration(seconds: 18));
        if (response.statusCode != 200) throw Exception('Match provider HTTP ${response.statusCode}');
        final body = await compute(jsonDecode, response.body) as Map<String, dynamic>;
        final errors = body['errors'];
        if ((errors is Map && errors.isNotEmpty) || (errors is List && errors.isNotEmpty)) {
          throw Exception('Match provider rejected the request; check the key or plan.');
        }
        if (body['response'] is! List) throw Exception('Invalid match provider response');
        return body['response'] as List;
      }));
      final result = <int, ExternalFixture>{};
      for (final row in pages.expand((page) => page)) {
        if (row is! Map) continue;
        final fixture = row['fixture'], teams = row['teams'], league = row['league'];
        if (fixture is! Map || teams is! Map || league is! Map) continue;
        final home = teams['home'], away = teams['away'], state = fixture['status'];
        if (home is! Map || away is! Map || state is! Map) continue;
        final id = fixture['id'], homeName = home['name'], awayName = away['name'];
        final leagueName = league['name'], country = league['country'];
        final date = DateTime.tryParse('${fixture['date']}');
        final status = '${state['short'] ?? ''}';
        if (id is! int || homeName is! String || awayName is! String || leagueName is! String || date == null) continue;
        if (!['NS', 'TBD', '1H', 'HT', '2H', 'ET', 'BT', 'P', 'LIVE'].contains(status)) continue;
        if (!_wanted(homeName, awayName, leagueName, '${country ?? ''}')) continue;
        result[id] = ExternalFixture(
          id: id, home: homeName, away: awayName, league: leagueName, country: '${country ?? ''}',
          homeLogo: home['logo'] is String ? home['logo'] as String : null,
          awayLogo: away['logo'] is String ? away['logo'] as String : null,
          start: date.toLocal(), status: status,
        );
      }
      final list = result.values.toList()..sort((a, b) => a.start.compareTo(b.start));
      if (db.getKv('football_api_key') != key) return [];
      db.setKv('football_fixtures_cache', jsonEncode(list.map((e) => e.toJson()).toList()));
      db.setKv('football_fixtures_at', '${DateTime.now().millisecondsSinceEpoch}');
      return list;
    } finally {
      network.close();
    }
  }
}

/// Links only when both teams and an approximately matching time appear in the EPG.
List<MatchSlot> matchingGuide(ExternalFixture fixture, List<MatchSlot> schedule) {
  if (!fixture.timeKnown) return const [];
  List<String> aliases(String name) {
    final n = normalizeForSearch(name);
    final values = <String>[n];
    if (n.contains('al ahly')) values.add(normalizeForSearch('الأهلي'));
    if (n.contains('real madrid')) values.add(normalizeForSearch('ريال مدريد'));
    if (n == 'egypt') values.add(normalizeForSearch('منتخب مصر'));
    if (n.contains('manchester city')) values.addAll([normalizeForSearch('مانشستر سيتي'), 'man city']);
    if (n.contains('manchester united')) values.addAll([normalizeForSearch('مانشستر يونايتد'), 'man utd']);
    if (n.contains('arsenal')) values.add(normalizeForSearch('أرسنال'));
    if (n.contains('barcelona')) values.add(normalizeForSearch('برشلونة'));
    return values;
  }
  final home = aliases(fixture.home), away = aliases(fixture.away);
  return schedule.where((slot) {
    final title = normalizeForSearch(slot.title);
    return slot.start.difference(fixture.start).abs() <= const Duration(minutes: 30) &&
        home.any(title.contains) && away.any(title.contains);
  }).toList();
}
