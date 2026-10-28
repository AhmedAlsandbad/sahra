import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/data/matches.dart';

void main() {
  final ahly = kTeams.firstWhere((team) => team.id == 'ahly');
  test('finds Al Ahly games against a named rival', () {
    expect(ahly.matches(normalizeForSearch('الأهلي ضد الهلال')), isTrue);
    expect(ahly.matches(normalizeForSearch('الأهلي ضد النصر')), isTrue);
  });
  test('does not mistake Al Ahly Saudi for the Egyptian club', () {
    expect(ahly.matches(normalizeForSearch('الأهلي السعودي ضد الهلال')), isFalse);
  });
}
