import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/catalog_repo.dart';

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
  test('keeps a usable cached episode list when the provider temporarily returns empty', () async {
    final db = Db.open(':memory:');
    final repo = CatalogRepo(db);
    bool usable(Map<String, dynamic> response) => parseEpisodes(response).isNotEmpty;
    final original = {'episodes': {'1': [{'id': '101', 'episode_num': 1}]}};
    await repo.details('series:1', () async => original, cacheUsable: usable);
    final result = await repo.details('series:1', () async => {'episodes': []},
        maxAge: Duration.zero, cacheUsable: usable);
    expect(parseEpisodes(result).single.id, 101);
    expect(parseEpisodes(repo.cachedDetails('series:1')!).single.id, 101);

    final empty = await repo.details('series:2', () async => {'episodes': []},
        maxAge: Duration.zero, cacheUsable: usable);
    expect(parseEpisodes(empty), isEmpty);
    db.raw.dispose();
  });


  test('details cache: fresh skips fetch, stale falls back on fetch failure, prune drops old rows',
      () async {
    final db = Db.open(':memory:');
    final repo = CatalogRepo(db);
    var fetches = 0;
    Future<Map<String, dynamic>> fetch() async {
      fetches++;
      return {'v': fetches};
    }

    expect((await repo.details('k', fetch))['v'], 1);
    // Fresh entry: no fetch, served from cache.
    expect((await repo.details('k', fetch))['v'], 1);
    expect(fetches, 1);
    // Stale entry + failing fetch: stale value is returned.
    final stale = await repo.details('k', () async => throw StateError('offline'),
        maxAge: Duration.zero);
    expect(stale['v'], 1);
    // Prune removes rows older than 90 days, keeps fresh ones.
    final now = DateTime.now().millisecondsSinceEpoch;
    db.raw.execute(
        "INSERT INTO details(key, json, fetched_at) VALUES('old', '{}', ?)",
        [now - const Duration(days: 91).inMilliseconds]);
    expect(repo.pruneDetails(nowMs: now), 1);
    expect(repo.cachedDetails('old'), isNull);
    expect(repo.cachedDetails('k'), isNotNull);
    // clearAll also clears EPG tables.
    db.raw.execute(
        "INSERT INTO epg(stream_id, start, stop, title, norm) VALUES(1, 0, 1, 't', 't')");
    db.raw.execute('INSERT INTO epg_fetch(stream_id, fetched_at) VALUES(1, 0)');
    repo.clearAll();
    expect(db.raw.select('SELECT 1 FROM epg'), isEmpty);
    expect(db.raw.select('SELECT 1 FROM epg_fetch'), isEmpty);
    expect(repo.cachedDetails('k'), isNull);
    db.raw.dispose();
  });
}
