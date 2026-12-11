import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/platform/mac_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];

  setUp(() {
    MacBridge.debugReset();
    MacBridge.debugSupported = true;
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacBridge.channel, (call) async {
      calls.add(call);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MacBridge.channel, null);
    MacBridge.debugReset();
  });

  List<String> methods() => [for (final c in calls) c.method];

  test('keep-awake is counted per owner and only sends on changes', () async {
    final a = Object(), b = Object();
    MacBridge.keepAwake(a, true);
    MacBridge.keepAwake(b, true);
    MacBridge.keepAwake(a, false);
    expect(MacBridge.debugAwake, isTrue);
    MacBridge.keepAwake(b, false);
    await pumpEventQueue();
    expect(MacBridge.debugAwake, isFalse);
    expect([for (final c in calls) (c.arguments as Map)['on']], [true, false]);
  });

  test('does nothing off macOS', () async {
    MacBridge.debugSupported = false;
    MacBridge.keepAwake(Object(), true);
    await MacBridge.applyWindowChrome(const Color(0xFF090C13));
    await pumpEventQueue();
    expect(calls, isEmpty);
  });

  test('window colour is sent once per colour', () async {
    await MacBridge.applyWindowChrome(const Color(0xFF090C13));
    await MacBridge.applyWindowChrome(const Color(0xFF090C13));
    await MacBridge.applyWindowChrome(const Color(0xFF0D0A0B));
    expect(methods(), ['windowChrome', 'windowChrome']);
    expect((calls.last.arguments as Map)['color'], 0xFF0D0A0B);
  });

  test('live items send no clock; VOD sends position and duration', () {
    const live = NowPlayingItem(title: 'MBC 1', live: true);
    const vod = NowPlayingItem(title: 'Film', subtitle: '2024', artwork: 'http://x/p.jpg');
    final l = NowPlayingSession.nowPlayingArgs(live,
        playing: true, position: const Duration(seconds: 50), duration: const Duration(hours: 9));
    final v = NowPlayingSession.nowPlayingArgs(vod,
        playing: false, position: const Duration(seconds: 50), duration: const Duration(minutes: 90));
    expect(l['positionMs'], 0);
    expect(l['durationMs'], 0);
    expect(l['live'], true);
    expect(v['positionMs'], 50000);
    expect(v['durationMs'], 90 * 60000);
    expect(v['artwork'], 'http://x/p.jpg');
  });

  group('session', () {
    late StreamController<bool> playing;
    late StreamController<Duration> duration, position;
    late List<String> actions;
    late NowPlayingItem item;

    NowPlayingSession start() => NowPlayingSession(
          playing: playing.stream,
          duration: duration.stream,
          position: position.stream,
          item: () => item,
          actions: NowPlayingActions(
            toggle: () => actions.add('toggle'),
            next: () => actions.add('next'),
            previous: () => actions.add('previous'),
            seekTo: (d) => actions.add('seek ${d.inSeconds}'),
          ),
        );

    setUp(() {
      playing = StreamController<bool>();
      duration = StreamController<Duration>();
      position = StreamController<Duration>();
      actions = [];
      item = const NowPlayingItem(title: 'Episode');
    });

    test('playing keeps the display awake and updates Now Playing', () async {
      final s = start();
      playing.add(true);
      await pumpEventQueue();
      expect(MacBridge.debugAwake, isTrue);
      expect(methods(), containsAllInOrder(['nowPlaying', 'keepAwake', 'nowPlaying']));
      expect((calls.lastWhere((c) => c.method == 'nowPlaying').arguments as Map)['playing'], true);

      playing.add(false);
      await pumpEventQueue();
      expect(MacBridge.debugAwake, isFalse);

      s.dispose();
      await pumpEventQueue();
      expect(methods().last, 'clearNowPlaying');
    });

    test('a seek (position jump) is resent, normal ticks are not', () async {
      final s = start();
      await pumpEventQueue();
      final before = calls.length;
      position.add(const Duration(milliseconds: 500));
      await pumpEventQueue();
      expect(calls.length, before);
      position.add(const Duration(minutes: 20));
      await pumpEventQueue();
      expect(calls.length, before + 1);
      s.dispose();
    });

    test('notifyItemChanged pushes the new item with a reset clock', () async {
      final s = start();
      playing.add(true);
      duration.add(const Duration(minutes: 40));
      position.add(const Duration(minutes: 20));
      await pumpEventQueue();
      calls.clear();
      item = const NowPlayingItem(title: 'Next episode', subtitle: 'S1:E2');
      s.notifyItemChanged();
      await pumpEventQueue();
      expect(calls.length, 1);
      final args = calls.single.arguments as Map;
      expect(args['title'], 'Next episode');
      expect(args['positionMs'], 0, reason: 'previous position must not leak');
      expect(args['durationMs'], 0);
      s.dispose();
    });

    test('live sessions do not subscribe to position', () async {
      item = const NowPlayingItem(title: 'Channel', live: true);
      final s = start();
      await pumpEventQueue();
      final before = calls.length;
      position.add(const Duration(hours: 3));
      await pumpEventQueue();
      expect(calls.length, before, reason: 'no position listener on live');
      item = const NowPlayingItem(title: 'Other channel', live: true);
      s.notifyItemChanged();
      await pumpEventQueue();
      expect(calls.length, before + 1);
      expect((calls.last.arguments as Map)['title'], 'Other channel');
      s.dispose();
    });

    test('system commands map to player actions', () async {
      final s = start();
      playing.add(true);
      await pumpEventQueue();
      s.handleCommand('pause', const {});
      s.handleCommand('play', const {}); // already playing: ignored
      s.handleCommand('toggle', const {});
      s.handleCommand('next', const {});
      s.handleCommand('previous', const {});
      s.handleCommand('seek', const {'positionMs': 61000});
      expect(actions, ['toggle', 'toggle', 'next', 'previous', 'seek 61']);

      item = const NowPlayingItem(title: 'Channel', live: true);
      s.handleCommand('seek', const {'positionMs': 1000});
      expect(actions.length, 5, reason: 'no scrubbing on live TV');

      s.dispose();
      s.handleCommand('toggle', const {});
      expect(actions.length, 5, reason: 'disposed sessions ignore commands');
    });

    test('a newer player takes over Now Playing', () async {
      final first = start();
      final second = NowPlayingSession(
        playing: const Stream.empty(),
        duration: const Stream.empty(),
        position: const Stream.empty(),
        item: () => const NowPlayingItem(title: 'Second'),
        actions: NowPlayingActions(toggle: () {}, next: () {}, previous: () {}, seekTo: (_) {}),
      );
      await pumpEventQueue();
      calls.clear();
      first.dispose();
      await pumpEventQueue();
      expect(methods(), isNot(contains('clearNowPlaying')), reason: 'only the active session clears');
      second.dispose();
      await pumpEventQueue();
      expect(methods(), contains('clearNowPlaying'));
    });
  });
}
