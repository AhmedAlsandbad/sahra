import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Color;
import 'package:window_manager/window_manager.dart';

/// Native macOS pieces that no Flutter plugin covers, implemented in
/// `tool/mac_native/MainFlutterWindow.swift` (copied in by tool/patch_platforms.sh):
///
/// * Now Playing: the keyboard media keys (F7 / F8 / F9), AirPods taps,
///   Control Center and the Touch Bar control the player, and show the title
///   and artwork, like Music, TV or Netflix in Safari.
/// * Keep awake: the display doesn't dim or sleep while a video plays.
/// * Window chrome: a dark title bar that blends into the app background.
///
/// Every call is a no-op on other platforms and never throws.
class MacBridge {
  MacBridge._();

  static const channel = MethodChannel('app.sahra/macos');

  /// Overridden by tests; null means "is this macOS".
  @visibleForTesting
  static bool? debugSupported;

  static bool get supported => debugSupported ?? (!kIsWeb && Platform.isMacOS);

  static Future<void> _call(String method, [Map<String, Object?>? args]) async {
    if (!supported) return;
    try {
      await channel.invokeMethod<void>(method, args);
    } catch (_) {
      // An older build without the native side: just do nothing.
    }
  }

  // ---------------------------------------------------------------- awake

  static final Set<Object> _awakeOwners = {};

  /// Keeps the display awake while at least one owner asks for it.
  static void keepAwake(Object owner, bool on) {
    final before = _awakeOwners.isNotEmpty;
    if (on) {
      _awakeOwners.add(owner);
    } else {
      _awakeOwners.remove(owner);
    }
    final after = _awakeOwners.isNotEmpty;
    if (before != after) unawaited(_call('keepAwake', {'on': after}));
  }

  @visibleForTesting
  static bool get debugAwake => _awakeOwners.isNotEmpty;

  // --------------------------------------------------------------- window

  static int? _windowColor;

  /// Height of the see-through title bar the app draws under, or 0 when the
  /// title bar is gone (full screen, picture-in-picture) or not on macOS.
  /// Content keeps the traffic lights clear by padding this much at the top.
  static final ValueNotifier<double> titleBarInset = ValueNotifier(0);

  static double _titleBarHeight = 0;
  static bool _titleBarHidden = false;
  static bool _fullScreen = false;
  static _FullScreenWatcher? _watcher;

  static void _updateInset() {
    titleBarInset.value = (_titleBarHidden || _fullScreen) ? 0 : _titleBarHeight;
  }

  /// Tells the layout the title bar is hidden (true) or back (false), for
  /// picture-in-picture and the borderless full-screen fallback.
  static void setTitleBarHidden(bool hidden) {
    if (!supported) return;
    _titleBarHidden = hidden;
    _updateInset();
  }

  @visibleForTesting
  static void debugSetTitleBar({double height = 28, bool fullScreen = false, bool hidden = false}) {
    _titleBarHeight = height;
    _fullScreen = fullScreen;
    _titleBarHidden = hidden;
    _updateInset();
  }

  /// Dark, title-less title bar painted in [background], so the window has
  /// no grey strip above the app. Call again after anything resets the title
  /// bar style (see [restoreTitleBar]).
  static Future<void> applyWindowChrome(Color background, {bool force = false}) async {
    final argb = background.toARGB32();
    if (!force && argb == _windowColor) return;
    _windowColor = argb;
    if (!supported) return;
    try {
      final h = await channel.invokeMethod<double>('windowChrome', {'color': argb, 'fullSize': true});
      if (h != null && h > 0 && h < 80) {
        _titleBarHeight = h;
        _updateInset();
      }
    } catch (_) {
      // An older build without the native side: just do nothing.
    }
    if (_watcher == null) {
      _watcher = _FullScreenWatcher();
      try {
        windowManager.addListener(_watcher!);
        _fullScreen = await windowManager.isFullScreen();
        _updateInset();
      } catch (_) {}
    }
  }

  /// Puts the normal title bar back after picture-in-picture or a fallback
  /// full screen, keeping the blended macOS look.
  static Future<void> restoreTitleBar() async {
    try {
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
    } catch (_) {}
    final c = _windowColor;
    if (c != null) await applyWindowChrome(Color(c), force: true);
    setTitleBarHidden(false);
  }

  // ----------------------------------------------------------- now playing

  static NowPlayingSession? _active;

  static void _install() {
    if (!supported || _handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler((call) async {
      if (call.method != 'command') return null;
      final args = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
      _active?.handleCommand(args['name'] as String? ?? '', args);
      return null;
    });
  }

  static bool _handlerInstalled = false;

  @visibleForTesting
  static void debugReset() {
    _awakeOwners.clear();
    _active = null;
    _handlerInstalled = false;
    _windowColor = null;
    _titleBarHeight = 0;
    _titleBarHidden = false;
    _fullScreen = false;
    titleBarInset.value = 0;
    debugSupported = null;
  }
}

/// What macOS shows in Control Center for the item that is playing.
@immutable
class NowPlayingItem {
  final String title;
  final String? subtitle;
  final String? artwork;
  final bool live;

  const NowPlayingItem({required this.title, this.subtitle, this.artwork, this.live = false});

  @override
  bool operator ==(Object other) =>
      other is NowPlayingItem &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.artwork == artwork &&
      other.live == live;

  @override
  int get hashCode => Object.hash(title, subtitle, artwork, live);
}

/// Player actions the system can trigger (media keys, AirPods, Control Center).
class NowPlayingActions {
  final VoidCallback toggle;
  final VoidCallback next;
  final VoidCallback previous;
  final void Function(Duration position) seekTo;

  const NowPlayingActions({
    required this.toggle,
    required this.next,
    required this.previous,
    required this.seekTo,
  });
}

/// Connects one player to macOS Now Playing and keeps the display awake
/// while it plays. The newest session owns the media keys; disposing it
/// clears Now Playing.
class NowPlayingSession {
  final NowPlayingItem Function() item;
  final NowPlayingActions actions;
  final List<StreamSubscription<dynamic>> _subs = [];

  bool _playing = false;
  Duration _duration = Duration.zero;
  Duration _position = Duration.zero;
  Duration _sentPosition = Duration.zero;
  final Stopwatch _sinceSent = Stopwatch();
  bool _disposed = false;

  NowPlayingSession({
    required Stream<bool> playing,
    required Stream<Duration> duration,
    required Stream<Duration> position,
    required this.item,
    required this.actions,
  }) {
    if (!MacBridge.supported) return;
    MacBridge._install();
    MacBridge._active = this;
    _subs.add(playing.listen((p) {
      if (p == _playing) return;
      _playing = p;
      MacBridge.keepAwake(this, p);
      _send();
    }));
    _subs.add(duration.listen((d) {
      if (d == _duration) return;
      _duration = d;
      _send();
    }));
    // Live items send no clock, so don't subscribe to position at all:
    // a live session's kind never changes (zap/recall stay live).
    // Channel/episode changes are pushed explicitly via
    // notifyItemChanged() instead of a periodic tick.
    if (!item().live) {
      _subs.add(position.listen((p) {
        _position = p;
        // macOS extrapolates the clock itself; only resend after a jump (seek).
        final expected = _sentPosition + (_playing ? _sinceSent.elapsed : Duration.zero);
        if ((p - expected).abs() > const Duration(seconds: 2)) _send();
      }));
    }
    _send();
  }

  /// The player switched item (zap, recall, next/switch episode):
  /// push the new title/artwork immediately and reset the clock so
  /// the previous item's position/duration never leak into it.
  void notifyItemChanged() {
    if (_disposed) return;
    _position = Duration.zero;
    _duration = Duration.zero;
    _send();
  }

  /// Sends the current state to macOS.
  void _send() {
    if (_disposed || MacBridge._active != this) return;
    final it = item();
    _sentPosition = _position;
    _sinceSent
      ..reset()
      ..start();
    unawaited(MacBridge._call('nowPlaying', nowPlayingArgs(it, playing: _playing, position: _position, duration: _duration)));
  }

  /// The payload for the native side (pure, for tests).
  @visibleForTesting
  static Map<String, Object?> nowPlayingArgs(NowPlayingItem it,
          {required bool playing, required Duration position, required Duration duration}) =>
      {
        'title': it.title,
        'subtitle': it.subtitle,
        'artwork': it.artwork,
        'live': it.live,
        'playing': playing,
        'positionMs': it.live ? 0 : position.inMilliseconds,
        'durationMs': it.live ? 0 : duration.inMilliseconds,
      };

  /// A system command arrived for this session.
  @visibleForTesting
  void handleCommand(String name, Map<String, Object?> args) {
    if (_disposed) return;
    switch (name) {
      case 'toggle':
        actions.toggle();
      case 'play':
        if (!_playing) actions.toggle();
      case 'pause':
        if (_playing) actions.toggle();
      case 'next':
        actions.next();
      case 'previous':
        actions.previous();
      case 'seek':
        final ms = args['positionMs'];
        if (ms is int && !item().live) actions.seekTo(Duration(milliseconds: ms));
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    MacBridge.keepAwake(this, false);
    if (MacBridge._active == this) {
      MacBridge._active = null;
      unawaited(MacBridge._call('clearNowPlaying'));
    }
  }
}

class _FullScreenWatcher with WindowListener {
  @override
  void onWindowEnterFullScreen() {
    MacBridge._fullScreen = true;
    MacBridge._updateInset();
  }

  @override
  void onWindowLeaveFullScreen() {
    MacBridge._fullScreen = false;
    MacBridge._updateInset();
  }
}
