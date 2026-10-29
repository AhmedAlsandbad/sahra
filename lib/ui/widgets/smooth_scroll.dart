import 'package:flutter/widgets.dart';

/// Mouse-wheel scrolling on desktop jumps ~100px per notch with no motion,
/// which reads as stutter. This controller turns each notch into a short
/// eased animation and chains quick notches into one continuous glide.
/// Trackpads and drags are untouched.
class SmoothScrollController extends ScrollController {
  SmoothScrollController({super.initialScrollOffset, super.keepScrollOffset, super.debugLabel});

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) =>
      _SmoothScrollPosition(
        physics: physics,
        context: context,
        initialPixels: initialScrollOffset,
        keepScrollOffset: keepScrollOffset,
        oldPosition: oldPosition,
        debugLabel: debugLabel,
      );
}

class _SmoothScrollPosition extends ScrollPositionWithSingleContext {
  _SmoothScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  double? _target;

  @override
  void pointerScroll(double delta) {
    if (delta == 0.0 || !hasContentDimensions) {
      super.pointerScroll(delta);
      return;
    }
    // Chain notches while a glide is running, so fast wheeling accelerates.
    final from = (activity is DrivenScrollActivity && _target != null) ? _target! : pixels;
    final to = (from + delta * 1.15).clamp(minScrollExtent, maxScrollExtent);
    if (to == pixels) return;
    _target = to;
    animateTo(to, duration: const Duration(milliseconds: 240), curve: Curves.easeOutCubic);
  }
}

/// True while this widget or any scrollable around it is moving. Used to skip
/// hover effects on cards that slide under a still cursor.
bool isScrolling(BuildContext context) {
  var s = context.findAncestorStateOfType<ScrollableState>();
  while (s != null) {
    if (s.position.isScrollingNotifier.value) return true;
    s = s.context.findAncestorStateOfType<ScrollableState>();
  }
  return false;
}
