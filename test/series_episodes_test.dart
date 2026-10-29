import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/models.dart';

void main() {
  test('reads episodes grouped by season in lists and numbered maps', () {
    final result = parseEpisodes({
      'episodes': {
        '1': [
          {'id': '101', 'episode_num': 1, 'title': 'First'},
          {'id': '102', 'episode_num': 2}
        ],
        '2': {
          '1': {'stream_id': '201', 'title': 'Third'},
          '2': {'id': 202}
        }
      }
    });
    expect(result.map((e) => (e.id, e.season, e.number)).toList(),
        [(101, 1, 1), (102, 1, 2), (201, 2, 1), (202, 2, 2)]);
  });

  test('reads a season wrapper and ignores invalid or duplicate ids', () {
    final result = parseEpisodes({
      'episodes': [
        {'id': 55, 'season': 3, 'episodes': [
          {'id': '301', 'episode_num': '1'},
          {'id': '301', 'episode_num': '1'},
          {'id': 'bad'}
        ]}
      ]
    });
    expect(result.map((e) => (e.id, e.season, e.number)).toList(), [(301, 3, 1)]);
  });
}
