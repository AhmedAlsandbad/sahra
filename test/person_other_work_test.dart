import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/tmdb.dart';
import 'package:sahra/ui/screens/person.dart';

void main() {
  final raw = <String, dynamic>{
    'name': 'Actor',
    'combined_credits': {
      'cast': [
        {'id': 1, 'title': 'Big Film', 'media_type': 'movie', 'popularity': 90, 'poster_path': '/a.jpg', 'release_date': '2020-01-01'},
        {'id': 2, 'name': 'Late Show', 'media_type': 'tv', 'popularity': 99, 'genre_ids': [10767]},
        {'id': 3, 'name': 'Drama Series', 'media_type': 'tv', 'popularity': 50, 'first_air_date': '2018-05-01'},
        {'id': 4, 'title': 'Owned Film', 'media_type': 'movie', 'popularity': 70},
        {'id': 5, 'title': 'Evening News', 'media_type': 'tv', 'popularity': 80, 'genre_ids': [10763]},
      ],
    },
  };

  test('person credits keep posters and drop talk shows and news', () {
    final info = TmdbService.parsePersonPayload(stripTmdbPersonPayload(raw), 7);
    expect(info.movies.map((r) => r.id), [1, 4]);
    expect(info.shows.map((r) => r.id), [3]);
    expect(info.movies.first.poster, 'https://image.tmdb.org/t/p/w342/a.jpg');
    expect(info.movies.first.year, '2020');
    expect(info.movies.first.popularity, 90);
  });

  test('other work skips what is already shown from the library', () {
    final info = TmdbService.parsePersonPayload(raw, 7);
    final byId = otherWork(info, {'4'}, const {});
    expect(byId.map((r) => r.id), [1, 3]);
    final byName = otherWork(info, const {}, {'big film'});
    expect(byName.map((r) => r.id), [4, 3]);
    expect(otherWork(info, const {}, const {}, max: 1).map((r) => r.id), [1]);
  });
}
