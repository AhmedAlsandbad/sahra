import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/tmdb.dart';

Map<String, dynamic> junk(int n) => {
      'adult': false,
      'belongs_to_collection': {'id': 1, 'name': 'Collection', 'poster_path': '/c.jpg'},
      'budget': 100000000,
      'homepage': 'https://example.com/${'x' * n}',
      'imdb_id': 'tt1234567',
      'popularity': 42.5,
      'production_companies': [
        for (var i = 0; i < 8; i++) {'id': i, 'name': 'Studio $i', 'logo_path': '/s$i.png', 'origin_country': 'US'},
      ],
      'production_countries': [
        {'iso_3166_1': 'US', 'name': 'United States of America'},
      ],
      'revenue': 500000000,
      'spoken_languages': [
        {'english_name': 'English', 'iso_639_1': 'en', 'name': 'English'},
      ],
      'video': false,
    };

Map<String, dynamic> movieFixture() => {
      ...junk(200),
      'id': 550,
      'title': 'Fight Club',
      'original_title': 'Fight Club',
      'original_language': 'en',
      'overview': 'An insomniac office worker forms an underground fight club.',
      'tagline': 'Mischief. Mayhem. Soap.',
      'status': 'Released',
      'release_date': '1999-10-15',
      'runtime': 139,
      'vote_average': 8.4,
      'vote_count': 27000,
      'backdrop_path': '/bd.jpg',
      'poster_path': '/ps.jpg',
      'genres': [
        {'id': 18, 'name': 'Drama'},
        {'id': 53, 'name': 'Thriller'},
      ],
      'images': {
        'backdrops': [
          for (var i = 0; i < 40; i++)
            {'file_path': '/b$i.jpg', 'width': 1920, 'height': 1080, 'vote_average': 5.0, 'iso_639_1': null},
        ],
        'posters': [
          for (var i = 0; i < 40; i++) {'file_path': '/p$i.jpg', 'width': 500, 'height': 750},
        ],
        'logos': [
          {'file_path': '/logo-fr.png', 'iso_639_1': 'fr', 'width': 800},
          {'file_path': '/logo-en.png', 'iso_639_1': 'en', 'width': 800},
          {'file_path': '/logo-ar.png', 'iso_639_1': 'ar', 'width': 800},
        ],
      },
      'credits': {
        'cast': [
          for (var i = 0; i < 30; i++)
            {
              'id': 100 + i,
              'name': 'Actor $i',
              'character': 'Role $i',
              'profile_path': '/a$i.jpg',
              'popularity': 10.0 - i,
              'cast_id': i,
              'credit_id': 'credit$i',
              'gender': 2,
              'known_for_department': 'Acting',
              'order': i,
            },
        ],
        'crew': [
          {'id': 1, 'name': 'Producer Pat', 'job': 'Producer', 'department': 'Production'},
          {'id': 2, 'name': 'David Fincher', 'job': 'Director', 'department': 'Directing'},
          {'id': 3, 'name': 'Editor Ed', 'job': 'Editor', 'department': 'Editing'},
        ],
      },
      'recommendations': {
        'page': 1,
        'total_pages': 5,
        'results': [
          {
            'id': 680,
            'title': 'Pulp Fiction',
            'original_title': 'Pulp Fiction',
            'release_date': '1994-09-10',
            'vote_average': 8.5,
            'overview': 'x' * 300,
            'backdrop_path': '/x.jpg',
            'genre_ids': [80, 53],
          },
          {'id': 13, 'title': 'Forrest Gump', 'release_date': '1994-07-06', 'vote_average': 8.5},
        ],
      },
      'similar': {
        'results': [
          {'id': 680, 'title': 'Pulp Fiction (dupe)', 'release_date': '1994-09-10'},
          {'id': 155, 'title': 'The Dark Knight', 'release_date': '2008-07-16', 'vote_average': 8.5},
          {'title': 'No id, skipped'},
        ],
      },
      'release_dates': {
        'results': [
          {
            'iso_3166_1': 'FR',
            'release_dates': [
              {'certification': '16', 'release_date': '1999-11-10', 'type': 3},
            ],
          },
          {
            'iso_3166_1': 'US',
            'release_dates': [
              {'certification': '', 'release_date': '1999-09-10', 'type': 1},
              {'certification': 'R', 'release_date': '1999-10-15', 'type': 3},
            ],
          },
          for (var i = 0; i < 20; i++)
            {
              'iso_3166_1': 'X$i',
              'release_dates': [
                {'certification': '18', 'release_date': '2000-01-01', 'type': 3},
              ],
            },
        ],
      },
    };

Map<String, dynamic> seriesFixture() => {
      ...junk(100),
      'id': 1396,
      'name': 'Breaking Bad',
      'original_name': 'Breaking Bad',
      'original_language': 'en',
      'overview': 'A chemistry teacher turns to cooking crystal meth.',
      'tagline': 'All hail the king.',
      'status': 'Ended',
      'first_air_date': '2008-01-20',
      'last_air_date': '2013-09-29',
      'episode_run_time': [47, 49],
      'vote_average': 8.9,
      'vote_count': 15000,
      'backdrop_path': '/bb.jpg',
      'poster_path': '/bbp.jpg',
      'genres': [
        {'id': 18, 'name': 'Drama'},
      ],
      'created_by': [
        {'id': 1, 'name': 'Vince Gilligan', 'profile_path': '/v.jpg', 'gender': 2},
      ],
      'networks': [
        {'id': 174, 'name': 'AMC', 'logo_path': '/amc.png', 'origin_country': 'US'},
      ],
      'seasons': [
        for (var i = 0; i < 6; i++) {'id': i, 'season_number': i, 'episode_count': 13, 'overview': 'y' * 200},
      ],
      'content_ratings': {
        'results': [
          {'iso_3166_1': 'DE', 'rating': '18'},
          {'iso_3166_1': 'US', 'rating': 'TV-MA'},
        ],
      },
      'credits': {
        'cast': [
          {'id': 17419, 'name': 'Bryan Cranston', 'character': 'Walter White', 'profile_path': '/bc.jpg'},
        ],
        'crew': <dynamic>[],
      },
      'images': {
        'logos': [
          {'file_path': '/bb-logo.png', 'iso_639_1': 'en'},
        ],
      },
    };

Map<String, dynamic> personFixture() => {
      'id': 287,
      'name': 'Brad Pitt',
      'profile_path': '/bp.jpg',
      'biography': 'William Bradley Pitt is an American actor.',
      'birthday': '1963-12-18',
      'place_of_birth': 'Shawnee, Oklahoma, USA',
      'known_for_department': 'Acting',
      'also_known_as': ['William Bradley Pitt'],
      'deathday': null,
      'gender': 2,
      'homepage': 'https://example.com',
      'imdb_id': 'nm0000093',
      'popularity': 30.0,
      'combined_credits': {
        'cast': [
          {
            'id': 550,
            'title': 'Fight Club',
            'original_title': 'Fight Club',
            'release_date': '1999-10-15',
            'media_type': 'movie',
            'popularity': 40.0,
            'character': 'Tyler Durden',
            'overview': 'z' * 400,
            'backdrop_path': '/x.jpg',
            'genre_ids': [18],
          },
          {
            'id': 1396,
            'name': 'Breaking Bad',
            'first_air_date': '2008-01-20',
            'media_type': 'tv',
            'popularity': 90.0,
            'character': 'Guest',
            'episode_count': 1,
          },
          {'title': 'No id, skipped', 'media_type': 'movie', 'popularity': 99.0},
        ],
        'crew': [
          for (var i = 0; i < 20; i++)
            {'id': i, 'title': 'Produced $i', 'job': 'Producer', 'media_type': 'movie', 'overview': 'w' * 200},
        ],
      },
    };

Map<String, dynamic> seasonFixture() => {
      'id': 3572,
      'name': 'Season 1',
      'overview': 'Season overview',
      'air_date': '2008-01-20',
      'poster_path': '/s1.jpg',
      'episodes': [
        for (var i = 1; i <= 7; i++)
          {
            'id': 62000 + i,
            'episode_number': i,
            'season_number': 1,
            'name': 'Episode $i',
            'overview': 'What happens in episode $i.',
            'still_path': '/still$i.jpg',
            'air_date': '2008-01-${20 + i}',
            'runtime': 47,
            'vote_average': 8.0,
            'guest_stars': [
              {'id': 1, 'name': 'Guest', 'character': 'Someone'},
            ],
            'crew': [
              {'id': 2, 'name': 'Director', 'job': 'Director'},
            ],
          },
        {'name': 'No number, skipped'},
      ],
    };

Map<String, Object?> infoMap(TmdbInfo i) => {
      'id': i.id,
      'backdrop': i.backdrop,
      'logo': i.logo,
      'poster': i.poster,
      'overview': i.overview,
      'genres': i.genres,
      'runtime': i.runtime,
      'vote': i.vote,
      'voteCount': i.voteCount,
      'tagline': i.tagline,
      'status': i.status,
      'certification': i.certification,
      'originalLanguage': i.originalLanguage,
      'originalTitle': i.originalTitle,
      'director': i.director,
      'creators': i.creators,
      'networks': i.networks,
      'releaseDate': i.releaseDate,
      'firstAirDate': i.firstAirDate,
      'lastAirDate': i.lastAirDate,
      'episodeRuntime': i.episodeRuntime,
      'cast': i.cast.map((c) => [c.name, c.character, c.photo, c.id]).toList(),
      'related': i.related.map((r) => [r.id, r.title, r.originalTitle, r.year]).toList(),
    };

void main() {
  test('movie: stripped payload parses identically and is far smaller', () {
    final raw = movieFixture();
    for (final lang in ['ar', 'en', 'fr', 'de']) {
      final stripped = stripTmdbTitlePayload(raw, lang);
      expect(infoMap(TmdbService.parseTitlePayload(stripped, 'movie', lang)),
          infoMap(TmdbService.parseTitlePayload(raw, 'movie', lang)),
          reason: 'language $lang');
      // One logo only, cast capped at 20, directors only.
      expect((stripped['images']['logos'] as List).length, 1);
      expect((stripped['credits']['cast'] as List).length, 20);
      expect((stripped['credits']['crew'] as List).length, 1);
    }
    final rawBytes = utf8.encode(jsonEncode(raw)).length;
    final strippedBytes = utf8.encode(jsonEncode(stripTmdbTitlePayload(raw, 'en'))).length;
    // ignore: avoid_print
    print('movie payload: $rawBytes -> $strippedBytes bytes');
    expect(strippedBytes, lessThan(rawBytes ~/ 3));
  });

  test('series: stripped payload parses identically', () {
    final raw = seriesFixture();
    final stripped = stripTmdbTitlePayload(raw, 'en');
    final a = TmdbService.parseTitlePayload(raw, 'tv', 'en');
    final b = TmdbService.parseTitlePayload(stripped, 'tv', 'en');
    expect(infoMap(b), infoMap(a));
    expect(b.certification, 'TV-MA');
    expect(b.creators, ['Vince Gilligan']);
    expect(b.networks, ['AMC']);
    expect(b.episodeRuntime, 47);
    expect(utf8.encode(jsonEncode(stripped)).length, lessThan(utf8.encode(jsonEncode(raw)).length ~/ 2));
  });

  test('person: stripped payload parses identically, crew dropped', () {
    final raw = personFixture();
    final stripped = stripTmdbPersonPayload(raw);
    Map<String, Object?> personMap(PersonInfo p) => {
          'id': p.id,
          'name': p.name,
          'photo': p.photo,
          'bio': p.bio,
          'birthday': p.birthday,
          'place': p.place,
          'department': p.department,
          'movies': p.movies.map((r) => [r.id, r.title, r.originalTitle, r.year]).toList(),
          'shows': p.shows.map((r) => [r.id, r.title, r.originalTitle, r.year]).toList(),
        };
    expect(personMap(TmdbService.parsePersonPayload(stripped, 287)),
        personMap(TmdbService.parsePersonPayload(raw, 287)));
    expect(stripped['combined_credits'].containsKey('crew'), isFalse);
    expect(utf8.encode(jsonEncode(stripped)).length, lessThan(utf8.encode(jsonEncode(raw)).length ~/ 3));
  });

  test('season: stripped payload parses identically', () {
    final raw = seasonFixture();
    final stripped = stripTmdbSeasonPayload(raw);
    expect(TmdbService.parseSeasonPayload(stripped), TmdbService.parseSeasonPayload(raw));
    expect(TmdbService.parseSeasonPayload(stripped).length, 7);
    expect(utf8.encode(jsonEncode(stripped)).length, lessThan(utf8.encode(jsonEncode(raw)).length ~/ 2));
  });

  test('empty / sparse payloads strip and parse without throwing', () {
    expect(stripTmdbTitlePayload({}, 'en')['credits'], isNull);
    expect(TmdbService.parseTitlePayload(stripTmdbTitlePayload({}, 'en'), 'movie', 'en').id, 0);
    expect(stripTmdbSeasonPayload({}), isEmpty);
    expect(TmdbService.parseSeasonPayload(stripTmdbSeasonPayload({})), isEmpty);
    expect(TmdbService.parsePersonPayload(stripTmdbPersonPayload({}), 1).name, '');
  });
}
