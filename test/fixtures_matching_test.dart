import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/football_fixtures.dart';
import 'package:sahra/data/matches.dart';

void main() {
  final time = DateTime(2026, 10, 29, 20);
  ExternalFixture fixture({String status = 'NS'}) => ExternalFixture(
    id: 1, home: 'Real Madrid', away: 'Barcelona', league: 'La Liga', start: time, status: status);
  MatchSlot slot(String title, DateTime start) => MatchSlot(
    team: kTeams.firstWhere((team) => team.id == 'madrid'), title: title,
    start: start, end: start.add(const Duration(hours: 2)), channels: const []);
  test('links a guide entry only for both teams near kickoff', () {
    expect(matchingGuide(fixture(), [slot('ريال مدريد ضد برشلونة', time)]), hasLength(1));
    expect(matchingGuide(fixture(), [slot('ريال مدريد ضد أرسنال', time)]), isEmpty);
    expect(matchingGuide(fixture(), [slot('ريال مدريد ضد برشلونة', time.add(const Duration(hours: 2)))]), isEmpty);
  });
  test('does not infer a channel if kickoff is unknown', () {
    expect(matchingGuide(fixture(status: 'TBD'), [slot('ريال مدريد ضد برشلونة', time)]), isEmpty);
  });
}
