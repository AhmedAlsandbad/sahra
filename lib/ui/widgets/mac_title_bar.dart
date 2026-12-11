import 'package:flutter/material.dart';
import 'package:window_manager/window_manager.dart';

import '../../platform/mac_bridge.dart';

/// macOS: the app draws under a see-through title bar, like Apple TV.
///
/// Adds the title bar height to the top padding (so app bars, SafeArea and
/// the top navigation keep the traffic lights clear) and makes that strip
/// drag the window, with a double click to zoom. Elsewhere it does nothing.
class MacTitleBarFrame extends StatelessWidget {
  final Widget child;
  const MacTitleBarFrame({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    if (!MacBridge.supported) return child;
    return ValueListenableBuilder<double>(
      valueListenable: MacBridge.titleBarInset,
      child: child,
      builder: (context, inset, child) {
        if (inset <= 0) return child!;
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            padding: mq.padding.copyWith(top: mq.padding.top + inset),
            viewPadding: mq.viewPadding.copyWith(top: mq.viewPadding.top + inset),
          ),
          child: Stack(children: [
            Positioned.fill(child: child!),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: inset,
              child: const DragToMoveArea(child: SizedBox.expand()),
            ),
          ]),
        );
      },
    );
  }
}
