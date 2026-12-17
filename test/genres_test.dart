import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/genres.dart';

void main() {
  test('folds Arabic and English spellings into one genre', () {
    expect(genreKey('Comedy'), 'Comedy');
    expect(genreKey(' كوميديا '), 'Comedy');
    expect(genreKey('كوميدي'), 'Comedy');
    expect(genreKey('دراما'), 'Drama');
    expect(genreKey('Sci-Fi & Fantasy'), 'Sci-Fi & Fantasy');
    expect(genreKey('Telenovela'), 'Telenovela');
  });

  test('aliases and labels', () {
    expect(genreAliases('Comedy'), containsAll(['comedy', 'كوميديا', 'كوميدي']));
    expect(genreAliases('Telenovela'), ['telenovela']);
    expect(genreLabel('Comedy', ar: true), 'كوميديا');
    expect(genreLabel('Comedy', ar: false), 'Comedy');
    expect(genreLabel('Telenovela', ar: true), 'Telenovela');
  });
}
