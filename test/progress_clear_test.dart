import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/db.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';

void main() {
  test('clearContinueWatching removes unfinished only, keeps watched', () {
    final db = Db.open(':memory:');
    final repo = ProgressRepo(db);
    ProgressEntry e(String key, {int pos = 0, bool watched = false, bool queued = false}) =>
        ProgressEntry(
          key: key,
          kind: 'movie',
          itemId: int.parse(key.substring(2)),
          title: key,
          positionMs: pos,
          durationMs: 3600000,
          watched: watched,
          queued: queued,
          updatedAt: 1,
        );
    repo.save(e('m:1', pos: 60000)); // in progress
    repo.save(e('m:2', queued: true)); // queued up next
    repo.save(e('m:3', pos: 3500000, watched: true)); // watched history
    repo.save(e('m:4', pos: 5000)); // barely started, below resume floor
    expect(repo.continueWatching().map((x) => x.key), containsAll(['m:1', 'm:2']));
    expect(repo.clearContinueWatching(), 2);
    expect(repo.continueWatching(), isEmpty);
    expect(repo.get('m:3')?.watched, isTrue);
    expect(repo.get('m:4'), isNotNull);
    db.raw.dispose();
  });
}
