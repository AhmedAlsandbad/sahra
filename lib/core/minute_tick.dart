import 'dart:async';

import 'package:flutter/widgets.dart';

/// Time until the next wall-clock minute boundary, so a tick lands
/// just as the displayed clock / now-next programme changes instead
/// of up to a minute late. Exactly on a boundary waits a full minute.
Duration delayToNextMinute(DateTime now) {
  final elapsedMs = now.second * 1000 + now.millisecond;
  return Duration(milliseconds: Duration.millisecondsPerMinute - elapsedMs);
}

/// Calls [onTick] on every minute boundary while the app is in the
/// foreground. Pauses when the app goes inactive/hidden/paused (no
/// point repainting a guide nobody can see) and ticks immediately on
/// resume so the clock is never stale when it comes back.
///
/// The owner must call [dispose]. [onTick] should still check
/// `mounted` (and TickerMode, for inactive tabs) before setState.
class MinuteTicker with WidgetsBindingObserver {
  final VoidCallback onTick;
  Timer? _timer;
  bool _disposed = false;

  MinuteTicker(this.onTick) {
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (_disposed) return;
    _timer = Timer(delayToNextMinute(DateTime.now()), () {
      onTick();
      _schedule();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        onTick();
        _schedule();
      case AppLifecycleState.inactive:
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _timer?.cancel();
        _timer = null;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    WidgetsBinding.instance.removeObserver(this);
  }
}
