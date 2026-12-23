// Pure player-UI decisions (unit-tested, no Flutter): which keyboard
// shortcuts must fall through to the focused control, and which bottom
// chrome controls fit at a given width.

/// True when a player keyboard shortcut must NOT run and the key should
/// fall through to whatever has focus.
///
/// - While a text field (channel search, subtitle search) has focus, every shortcut falls
///   through (typing "f" must not toggle fullscreen, space must insert a
///   space, backspace must delete) — except Escape, which closes the
///   drawer.
/// - Enter is only a shortcut while a digit-entry channel number is
///   pending; otherwise it belongs to the focused button / text field.
/// - Space and the arrow keys belong to a focused button, slider or text
///   field (activate it, adjust it, move the caret / focus) instead of
///   toggling playback, seeking, zapping or changing volume.
bool playerShortcutFallsThrough({
  required bool escape,
  required bool enter,
  required bool spaceOrArrow,
  required bool textEditingFocused,
  required bool digitEntryPending,
  required bool controlFocused,
}) {
  if (escape) return false;
  if (textEditingFocused) return true;
  if (enter) return !digitEntryPending;
  if (spaceOrArrow && controlFocused) return true;
  return false;
}

/// Which bottom-chrome controls are shown at a given row width.
///
/// Below [compactWidth] the row drops what already lives in a panel —
/// playback speed (audio/subtitles panel), picture-in-picture and the
/// volume slider (picture & sound panel; the mute button stays) — plus
/// the time readout, next-episode button and last-channel recall. Below
/// [narrowWidth] the ±10s / channel-zap buttons go too (center transport
/// on touch, J/L and arrow keys, and the channel drawer still cover
/// them), which keeps the worst case (episode with every button) inside
/// a 390px phone row.
class PlayerChromeLayout {
  const PlayerChromeLayout._({
    required this.compact,
    required this.showSeekOrZap,
    required this.showTime,
    required this.showNextEpisode,
    required this.showSpeed,
    required this.showPip,
    required this.showRecall,
    required this.collapseVolumeSlider,
  });

  static const compactWidth = 760.0;
  static const narrowWidth = 400.0;

  final bool compact;
  final bool showSeekOrZap;
  final bool showTime;
  final bool showNextEpisode;
  final bool showSpeed;
  final bool showPip;
  final bool showRecall;
  final bool collapseVolumeSlider;
}

PlayerChromeLayout playerChromeLayout(double rowWidth) {
  final compact = rowWidth < PlayerChromeLayout.compactWidth;
  return PlayerChromeLayout._(
    compact: compact,
    showSeekOrZap: rowWidth >= PlayerChromeLayout.narrowWidth,
    showTime: !compact,
    showNextEpisode: !compact,
    showSpeed: !compact,
    showPip: !compact,
    showRecall: !compact,
    collapseVolumeSlider: compact,
  );
}

/// What a double tap / double click on the video does.
enum SurfaceDoubleTap { seekBack, seekForward, fullscreen, togglePlay }

/// Desktop: a double click anywhere toggles fullscreen, like QuickTime,
/// IINA or Netflix in a browser. Touch: the outer thirds seek ±10s on
/// video-on-demand and the middle toggles playback.
SurfaceDoubleTap surfaceDoubleTap({
  required bool desktop,
  required bool live,
  required double x,
  required double width,
}) {
  if (desktop) return SurfaceDoubleTap.fullscreen;
  if (!live && x < width / 3) return SurfaceDoubleTap.seekBack;
  if (!live && x > width * 2 / 3) return SurfaceDoubleTap.seekForward;
  return SurfaceDoubleTap.togglePlay;
}

/// Tells a desktop double click from two single clicks without delaying
/// the first one: the first click acts at once (play / pause), and a
/// second click close enough in time and place counts as a double click.
class ClickTracker {
  ClickTracker({this.window = const Duration(milliseconds: 350), this.slop = 24});

  final Duration window;
  final double slop;
  Duration? _lastAt;
  double _lastX = 0, _lastY = 0;

  /// Records a click at [at] (any monotonic clock) and position; true when
  /// it completes a double click. A double click resets, so a third click
  /// starts over.
  bool isDoubleClick(Duration at, double x, double y) {
    final last = _lastAt;
    final near = (x - _lastX).abs() <= slop && (y - _lastY).abs() <= slop;
    if (last != null && at - last <= window && at >= last && near) {
      _lastAt = null;
      return true;
    }
    _lastAt = at;
    _lastX = x;
    _lastY = y;
    return false;
  }
}

/// Polls [read] until it returns [want] or [timeout] passes; true when it
/// got there. macOS full screen is an animated transition, so the window
/// only reports it a moment after the request.
Future<bool> waitForWindowState(
  Future<bool> Function() read,
  bool want, {
  Duration timeout = const Duration(milliseconds: 1500),
  Duration step = const Duration(milliseconds: 50),
}) async {
  final sw = Stopwatch()..start();
  while (true) {
    if (await read() == want) return true;
    if (sw.elapsed >= timeout) return false;
    await Future<void>.delayed(step);
  }
}
