import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Visible keyboard-focus ring (design spec Wave 1, HIG accessibility floor).
///
/// Wraps a focusable child (InkWell/IconButton) without adding a tab stop of
/// its own: it only observes focus within and paints an accent ring, so the
/// shell's nav links, search pill and avatar read as clearly as the poster
/// cards already do. Motion respects Reduce Motion via [Motion.fast]
/// collapsing to an instant swap when animations are disabled.
class FocusRing extends StatefulWidget {
  final Widget child;
  final BorderRadius borderRadius;

  const FocusRing({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(Radii.m)),
  });

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused != _focused) setState(() => _focused = focused);
      },
      child: AnimatedContainer(
        duration: reduceMotion ? Duration.zero : Motion.fast,
        curve: Motion.standard,
        // Foreground so the ring overlays the edge and never shifts layout.
        foregroundDecoration: BoxDecoration(
          borderRadius: widget.borderRadius,
          border: Border.all(
            color: _focused ? kAccent : Colors.transparent,
            width: 2,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}
