import 'package:flutter/widgets.dart';

/// Uses Flutter's native pointer and trackpad scrolling without an added delay.
class SmoothScrollController extends ScrollController {
  SmoothScrollController({super.initialScrollOffset, super.keepScrollOffset, super.debugLabel});
}

/// True while this widget or any scrollable around it is moving.
bool isScrolling(BuildContext context) {
  var s = context.findAncestorStateOfType<ScrollableState>();
  while (s != null) {
    if (s.position.isScrollingNotifier.value) return true;
    s = s.context.findAncestorStateOfType<ScrollableState>();
  }
  return false;
}
