import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Uses library artwork beneath a dark theme tint, keeping content legible.
class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette.current;
    // A calm, static backdrop: blue-tinted near-black with a soft glow at the
    // top. (Artwork behind every screen made text and grids noisy.)
    return Stack(children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color.lerp(p.bg, p.glow, 0.35)!, p.bg, p.bg],
                stops: const [0, 0.32, 1],
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.75, -1.35),
                  radius: 0.85,
                  colors: [p.glow.withValues(alpha: 0.55), p.glow.withValues(alpha: 0)],
                ),
              ),
            ),
          ),
        ),
      ),
      if (p.id == 'red')
        PositionedDirectional(
          end: 32, bottom: 26,
          child: IgnorePointer(
            child: Image.asset('assets/al_ahly.png',
                width: 210, height: 210, fit: BoxFit.contain, cacheWidth: 128,
                opacity: const AlwaysStoppedAnimation(0.06)),
          ),
        ),
      child,
    ]);
  }
}
