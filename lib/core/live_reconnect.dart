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
    this.stallTimeout = const Duration(seconds: 5),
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
  // After an open/reopen/resume the stall clock is anchored to the first
  // position *advance*, not to when open() returned: until that advance
  // lands, the deadline is [_awaitingSince] + [stallTimeout] (a stream that
  // opens but never delivers frames still times out), and the advance
  // itself becomes the new progress anchor.
  bool _awaitingAdvance = false;
  DateTime? _awaitingSince;
  // Frames started flowing while a reconnect was still in flight (the
  // player only reports the reopen after open() completes).
  bool _advancedWhileWaiting = false;
  DateTime? _advancedWhileWaitingAt;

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
    _awaitingAdvance = true;
    _awaitingSince = now;
    _advancedWhileWaiting = false;
    _advancedWhileWaitingAt = null;
    _stallSuppressedUntil = null;
  }

  /// Reports a failure. Returns the delay before the next attempt, or null
  /// when a reconnect is already pending (duplicate signals are ignored).
  Duration? onFailure(DateTime now) {
    if (_waiting) return null;
    _waiting = true;
    _attempts++;
    _healthySince = null;
    _awaitingAdvance = false;
    _awaitingSince = null;
    _advancedWhileWaiting = false;
    _advancedWhileWaitingAt = null;
    return delayFor(_attempts);
  }

  /// The stream was reopened. This does not reset the progress clock by
  /// itself: the stream has [stallTimeout] from [now] to produce its first
  /// position advance, and that advance is what re-anchors the clock. If
  /// frames already advanced while the reopen was in flight, that progress
  /// is kept instead of being wiped.
  void onReopened(DateTime now) {
    _waiting = false;
    if (_advancedWhileWaiting) {
      _awaitingAdvance = false;
      _awaitingSince = null;
      _healthySince ??= _advancedWhileWaitingAt;
      _advancedWhileWaiting = false;
      _advancedWhileWaitingAt = null;
      return;
    }
    _lastPosition = null;
    _awaitingAdvance = true;
    _awaitingSince = now;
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
    if (_waiting) {
      _advancedWhileWaiting = true;
      _advancedWhileWaitingAt ??= now;
      return;
    }
    _awaitingAdvance = false;
    _awaitingSince = null;
    _healthySince ??= now;
    if (_attempts > 0 && now.difference(_healthySince!) >= healthyResetAfter) _attempts = 0;
  }

  /// The user paused while a reconnect was pending and the caller cancelled
  /// its timer: forget the pending attempt so the stall watchdog can
  /// schedule a fresh one after resume, instead of [isStalled] and
  /// [onFailure] staying blocked by a wait that will never fire. The
  /// attempt count (and therefore [recovering]) is kept.
  void cancelPending() {
    _waiting = false;
    _advancedWhileWaiting = false;
    _advancedWhileWaitingAt = null;
  }

  /// Playback resumed after a user pause: restart the stall clock.
  void resumed(DateTime now) {
    _lastPosition = null;
    _awaitingAdvance = true;
    _awaitingSince = now;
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
    if (_waiting || !wantsPlayback) return false;
    final suppressedUntil = _stallSuppressedUntil;
    if (suppressedUntil != null && now.isBefore(suppressedUntil)) {
      // Slide the clock so a stream frozen since before the switch is
      // reported right after the window, not a full timeout later.
      final floor = suppressedUntil.subtract(stallTimeout);
      if (_lastProgressAt != null && _lastProgressAt!.isBefore(floor)) {
        _lastProgressAt = floor;
      }
      if (_awaitingSince != null && _awaitingSince!.isBefore(floor)) {
        _awaitingSince = floor;
      }
      return false;
    }
    final anchor = _awaitingAdvance ? _awaitingSince : _lastProgressAt;
    if (anchor == null) return false;
    return now.difference(anchor) > stallTimeout;
  }
}
