import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/live_reconnect.dart';

void main() {
  final t0 = DateTime(2026, 1, 1, 20);
  DateTime at(int seconds) => t0.add(Duration(seconds: seconds));

  test('backoff is 1, 2, 4, 8 then capped at 15 seconds', () {
    final p = LiveReconnectPolicy();
    expect([for (var i = 1; i <= 8; i++) p.delayFor(i).inSeconds], [1, 2, 4, 8, 15, 15, 15, 15]);
  });

  test('failures escalate, duplicates are ignored and attempts never stop', () {
    final p = LiveReconnectPolicy()..start(t0);
    final delays = <int>[];
    for (var i = 0; i < 7; i++) {
      final d = p.onFailure(at(i * 20))!;
      expect(p.onFailure(at(i * 20)), isNull, reason: 'duplicate while waiting');
      delays.add(d.inSeconds);
      p.onReopened(at(i * 20 + 1));
    }
    expect(delays, [1, 2, 4, 8, 15, 15, 15]);
    expect(p.attempts, 7);
    expect(p.recovering, isTrue);
  });

  test('manual retry shows after 5 attempts while recovering', () {
    final p = LiveReconnectPolicy()..start(t0);
    for (var i = 0; i < 4; i++) {
      p.onFailure(at(i));
      p.onReopened(at(i));
    }
    expect(p.showManualRetry, isFalse);
    p.onFailure(at(10));
    expect(p.showManualRetry, isTrue);
  });

  test('stall after 8s without progress, not while paused or waiting', () {
    final p = LiveReconnectPolicy()..start(t0);
    p.onPosition(const Duration(seconds: 1), at(1));
    p.onPosition(const Duration(seconds: 2), at(2));
    expect(p.isStalled(at(9), wantsPlayback: true), isFalse);
    expect(p.isStalled(at(11), wantsPlayback: true), isTrue);
    expect(p.isStalled(at(11), wantsPlayback: false), isFalse, reason: 'user paused');
    p.onFailure(at(11));
    expect(p.isStalled(at(40), wantsPlayback: true), isFalse, reason: 'reconnect pending');
    p.onReopened(at(41));
    expect(p.isStalled(at(48), wantsPlayback: true), isFalse);
    expect(p.isStalled(at(50), wantsPlayback: true), isTrue);
    p.resumed(at(50));
    expect(p.isStalled(at(55), wantsPlayback: true), isFalse);
  });

  test('30s of healthy playback resets the backoff', () {
    final p = LiveReconnectPolicy()..start(t0);
    p.onFailure(at(0));
    p.onReopened(at(1));
    p.onFailure(at(10));
    p.onReopened(at(12));
    expect(p.attempts, 2);
    for (var s = 13; s <= 40; s++) {
      p.onPosition(Duration(seconds: s), at(s));
    }
    expect(p.recovering, isFalse, reason: 'playing again hides the overlay');
    expect(p.attempts, 2, reason: 'not yet 30s healthy');
    for (var s = 41; s <= 50; s++) {
      p.onPosition(Duration(seconds: s), at(s));
    }
    expect(p.attempts, 0);
    expect(p.onFailure(at(60))!.inSeconds, 1);
  });

  test('track-switch suppression hides the freeze, then reports a real stall', () {
    final p = LiveReconnectPolicy()..start(t0);
    p.onPosition(const Duration(seconds: 1), at(1));
    p.onPosition(const Duration(seconds: 2), at(2));
    // Switch at 9s freezes position; without suppression this stalls at 11s.
    p.suppressStall(at(9));
    expect(p.isStalled(at(11), wantsPlayback: true), isFalse, reason: 'inside 3s window');
    expect(p.isStalled(at(13), wantsPlayback: true), isTrue,
        reason: 'still frozen after the window: reported, not another 8s later');
  });

  test('progress during suppression clears the stall; start() clears suppression', () {
    final p = LiveReconnectPolicy()..start(t0);
    p.onPosition(const Duration(seconds: 1), at(1));
    p.onPosition(const Duration(seconds: 2), at(2));
    p.suppressStall(at(9));
    p.onPosition(const Duration(seconds: 3), at(11)); // switch rebuffered, playing again
    expect(p.isStalled(at(13), wantsPlayback: true), isFalse);
    p.suppressStall(at(13), duration: const Duration(seconds: 30));
    p.start(at(14));
    expect(p.isStalled(at(23), wantsPlayback: true), isTrue,
        reason: 'new channel is not covered by the old suppression');
  });

  test('start() on a new channel clears everything', () {
    final p = LiveReconnectPolicy()..start(t0);
    p.onFailure(at(0));
    p.start(at(5));
    expect(p.attempts, 0);
    expect(p.waiting, isFalse);
    expect(p.recovering, isFalse);
    expect(p.onFailure(at(6))!.inSeconds, 1);
  });
}
