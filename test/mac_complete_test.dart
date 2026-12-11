import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/strings.dart';
import 'package:sahra/core/theme.dart';
import 'package:sahra/data/models.dart';
import 'package:sahra/data/progress_repo.dart';
import 'package:sahra/data/trakt.dart';
import 'package:sahra/state/new_episodes.dart';
import 'package:sahra/ui/widgets/mac_icons.dart';
import 'package:sahra/ui/widgets/shortcuts_sheet.dart';
import 'package:sahra/ui/widgets/stream_preview.dart';

ProgressEntry _local({int pos = 600000, int dur = 6000000, bool watched = false, bool queued = false, int at = 0}) =>
    ProgressEntry(
      key: 'm:1', kind: 'movie', itemId: 1, title: 'x',
      positionMs: pos, durationMs: dur, watched: watched, queued: queued, updatedAt: at,
    );

void main() {
  group('Trakt playback', () {
    const body = '''[
      {"progress": 42.5, "paused_at": "2026-12-10T20:00:00.000Z", "type": "movie",
       "movie": {"runtime": 120, "ids": {"tmdb": 603}}},
      {"progress": 10, "paused_at": "2026-12-10T21:00:00.000Z", "type": "episode",
       "episode": {"season": 2, "number": 5, "runtime": 45}, "show": {"ids": {"tmdb": 1399}}},
      {"progress": 50, "paused_at": "2026-12-10T21:00:00.000Z", "type": "movie", "movie": {"ids": {}}},
      {"progress": "bad", "paused_at": "x", "type": "movie"}
    ]''';

    test('parses movies and episodes, skips rows without ids', () {
      final rows = TraktService.parsePlayback(body);
      expect(rows, hasLength(2));
      expect(rows[0].tmdb, 603);
      expect(rows[0].isEpisode, isFalse);
      expect(rows[0].runtimeMs, 120 * 60000);
      expect(rows[1].isEpisode, isTrue);
      expect((rows[1].season, rows[1].episode), (2, 5));
      expect(rows[1].runtimeMs, 45 * 60000);
    });

    test('bad JSON gives an empty list', () {
      expect(TraktService.parsePlayback('nope'), isEmpty);
      expect(TraktService.parsePlayback('{}'), isEmpty);
    });
  });

  group('remote resume point', () {
    const later = 10 * 60000;
    test('newer remote point moves the position', () {
      expect(remoteResumePosition(_local(at: 0), progress: 50, pausedAt: later), (3000000, 6000000));
    });
    test('no local entry uses the runtime', () {
      expect(remoteResumePosition(null, progress: 25, pausedAt: later, runtimeMs: 4000000), (1000000, 4000000));
      expect(remoteResumePosition(null, progress: 25, pausedAt: later), isNull);
    });
    test('local stays when newer, watched, or close', () {
      expect(remoteResumePosition(_local(at: later), progress: 50, pausedAt: later), isNull);
      expect(remoteResumePosition(_local(watched: true), progress: 50, pausedAt: later), isNull);
      expect(remoteResumePosition(_local(pos: 3005000), progress: 50, pausedAt: later), isNull);
    });
    test('finished or barely started points are ignored', () {
      expect(remoteResumePosition(_local(), progress: 95, pausedAt: later), isNull);
      expect(remoteResumePosition(_local(), progress: 0, pausedAt: later), isNull);
      expect(remoteResumePosition(_local(), progress: 0.1, pausedAt: later), isNull);
    });
  });

  group('new episodes', () {
    test('only followed series whose stamp moved forward', () {
      expect(seriesWithNewEpisodes({1: 100, 2: 100, 3: 0}, {1: 200, 2: 100, 3: 300, 4: 50}), [1]);
    });
    test('alert text', () {
      expect(newEpisodesBody(['A'], ar: false), 'A');
      expect(newEpisodesBody(['A', 'B'], ar: false), 'A and B');
      expect(newEpisodesBody(['A', 'B', 'C', 'D'], ar: false), 'A, B and 2 more');
      expect(newEpisodesBody(['أ', 'ب'], ar: true), 'أ وب');
      expect(newEpisodesBody([], ar: true), '');
    });
  });

  test('preview starts a fifth of the way in, within limits', () {
    expect(previewStart(null), const Duration(minutes: 8));
    expect(previewStart(100), const Duration(minutes: 20));
    expect(previewStart(45), const Duration(seconds: 540));
    expect(previewStart(200), const Duration(minutes: 20));
    expect(previewStart(8), const Duration(minutes: 1));
  });

  test('Mac icons swap only on Mac', () {
    debugMacIcons = true;
    expect(macIcon(Icons.close_rounded), CupertinoIcons.xmark);
    expect(macIcon(Icons.ac_unit), Icons.ac_unit);
    debugMacIcons = false;
    expect(macIcon(Icons.close_rounded), Icons.close_rounded);
    debugMacIcons = null;
  });

  test('theme follows the system only on auto', () {
    expect(Palette.resolve(Palette.autoId, Brightness.light).id, 'light');
    expect(Palette.resolve(Palette.autoId, Brightness.dark).id, 'graphite');
    expect(Palette.resolve('light', Brightness.dark).id, 'light');
    expect(Palette.light.isDark, isFalse);
    expect(Palette.graphite.isDark, isTrue);
    expect(Palette.all.map((p) => p.id).toSet(), hasLength(Palette.all.length));
  });

  test('shortcuts list uses ⌘ on Mac and Ctrl elsewhere', () {
    debugShortcutsMac = true;
    final mac = shortcutGroups(const S.lang(false));
    expect(mac.first.$2.first.$1.first, ['⌘', 'K']);
    debugShortcutsMac = false;
    final win = shortcutGroups(const S.lang(false));
    expect(win.first.$2.first.$1.first, ['Ctrl', 'K']);
    expect(win.expand((g) => g.$2).every((r) => r.$1.isNotEmpty && r.$2.isNotEmpty), isTrue);
    debugShortcutsMac = null;
  });
}
