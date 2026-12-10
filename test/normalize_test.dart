import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/normalize.dart';
import 'package:sahra/data/models.dart';

void main() {
  test('hoisted patterns keep normalisation and cleanup behaviour', () {
    expect(normalizeForSearch('أحمد'), 'احمد');
    expect(normalizeForSearch('إسلام آمن'), 'اسلام امن');
    expect(cleanTitle('Movie Name -'), 'Movie Name');
    expect(cleanCategory('[Action]'), 'Action');
    expect(episodeTitle('Episode 3', 3, false), 'Episode 3');
    expect(episodeTitle('ep 4', 4, true), 'الحلقة 4');
    expect(episodeTitle('Pilot', 1, false), 'Pilot');
  });

  test('Category.title is computed once', () {
    final c = Category('1', '[Action]');
    expect(c.title, 'Action');
    expect(identical(c.title, c.title), isTrue);
  });
}
