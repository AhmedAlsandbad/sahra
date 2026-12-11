/// Pure state machine for live-stream auto-reconnect: no timers, no I/O, so
/// it can be unit-tested. The player feeds it events (position ticks,
/// failures, reopen results) and owns the actual timers.
///
/// - A failure (player error, `completed` on a live stream, or a stall with
///   no position change for [stallTimeout]) starts a reconnect; the delay
///   before attempt n is 1s, 2s, 4s, 8s, then [maxDelay] (15s) for every
///   later attempt. Attempts continue while the player is open.
/// - After [healthyResetAfter] of continuous progress the attempt counter
///   resets, so the next drop starts again at 1s.
/// - [showManualRetry] turns on once [manualRetryAfter] attempts failed.
class LiveReconnectPolicy {
  LiveReconnectPolicy({
    this.stallTimeout = const Duration(seconds: 8),
    this.healthyResetAfter = const Duration(seconds: 30),
    this.maxDelay = const Duration(seconds: 15),
    this.manualRetryAfter = 5,
  });

  final Duration stallTimeout;
  final Duration healthyResetAfter;
  final Duration maxDelay;
  final int manualRetryAfter;

  int _attempts = 0;
  bool _waiting = false;
  DateTime? _lastProgressAt;
  Duration? _lastPosition;
  DateTime? _healthySince;
  DateTime? _stallSuppressedUntil;

  /// Reconnect attempts since playback was last healthy for
  /// [healthyResetAfter].
  int get attempts => _attempts;

  /// A reconnect is scheduled or in flight.
  bool get waiting => _waiting;

  /// The stream dropped and hasn't played since: show the overlay.
  bool get recovering => _attempts > 0 && _healthySince == null;

  bool get showManualRetry => recovering && _attempts >= manualRetryAfter;

  /// Delay before reconnect attempt [attempt] (1-based).
  Duration delayFor(int attempt) {
    var seconds = 1;
    for (var i = 1; i < attempt && seconds < maxDelay.inSeconds; i++) {
      seconds *= 2;
    }
    final d = Duration(seconds: seconds);
    return d > maxDelay ? maxDelay : d;
  }

  /// A new channel (or a fresh open by the user): forget previous failures
  /// and give the stream [stallTimeout] to start.
  void start(DateTime now) {
    _attempts = 0;
    _waiting = false;
    _healthySince = null;
    _lastPosition = null;
    _lastProgressAt = now;
    _stallSuppressedUntil = null;
  }

  /// Reports a failure. Returns the delay before the next attempt, or null
  /// when a reconnect is already pending (duplicate signals are ignored).
  Duration? onFailure(DateTime now) {
    if (_waiting) return null;
    _waiting = true;
    _attempts++;
    _healthySince = null;
    return delayFor(_attempts);
  }

  /// The stream was reopened; it now has [stallTimeout] to make progress.
  void onReopened(DateTime now) {
    _waiting = false;
    _lastPosition = null;
    _lastProgressAt = now;
  }

  /// Position update from the player.
  void onPosition(Duration position, DateTime now) {
    if (_lastPosition == position) return;
    final first = _lastPosition == null;
    _lastPosition = position;
    // The first position after an open is where playback starts, not
    // progress; only a change after that counts.
    if (first) return;
    _lastProgressAt = now;
    if (_waiting) return;
    _healthySince ??= now;
    if (_attempts > 0 && now.difference(_healthySince!) >= healthyResetAfter) _attempts = 0;
  }

  /// Playback resumed after a user pause: restart the stall clock.
  void resumed(DateTime now) {
    _lastPosition = null;
    _lastProgressAt = now;
  }

  /// An audio/subtitle switch can freeze position for a few seconds while
  /// mpv rebuffers; that is not a stall. Suppress stall verdicts for
  /// [duration] (call again when the switch completes). If the stream is
  /// still frozen when the window ends, the next watchdog tick reports it.
  void suppressStall(DateTime now, {Duration duration = const Duration(seconds: 3)}) {
    final until = now.add(duration);
    if (_stallSuppressedUntil == null || until.isAfter(_stallSuppressedUntil!)) {
      _stallSuppressedUntil = until;
    }
  }

  /// True when the stream should be playing but hasn't moved for
  /// [stallTimeout]. Never true while paused by the user or while a
  /// reconnect is pending.
  bool isStalled(DateTime now, {required bool wantsPlayback}) {
    final last = _lastProgressAt;
    if (_waiting || !wantsPlayback || last == null) return false;
    final suppressedUntil = _stallSuppressedUntil;
    if (suppressedUntil != null && now.isBefore(suppressedUntil)) {
      // Slide the clock so a stream frozen since before the switch is
      // reported right after the window, not a full timeout later.
      final floor = suppressedUntil.subtract(stallTimeout);
      if (last.isBefore(floor)) _lastProgressAt = floor;
      return false;
    }
    return now.difference(_lastProgressAt!) > stallTimeout;
  }
}
