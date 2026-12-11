import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/state/prefs.dart';

void main() {
  test('recent searches: newest first, deduped, capped, clearable', () {
    final prefs = Prefs(Db.open(':memory:'));
    expect(prefs.recentSearches, isEmpty);

    prefs.addRecentSearch('  Dune ');
    prefs.addRecentSearch('الكهف');
    prefs.addRecentSearch('dune'); // same search, different case: moves to top
    expect(prefs.recentSearches, ['dune', 'الكهف']);

    prefs.addRecentSearch('   '); // blank ignored
    expect(prefs.recentSearches.length, 2);

    for (var i = 0; i < 15; i++) {
      prefs.addRecentSearch('q$i');
    }
    expect(prefs.recentSearches.length, Prefs.maxRecentSearches);
    expect(prefs.recentSearches.first, 'q14');

    prefs.clearRecentSearches();
    expect(prefs.recentSearches, isEmpty);
  });
}
