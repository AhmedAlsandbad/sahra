import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// Soft ambient lighting behind every page: a glow from the theme colour at
/// the top, a faint accent haze at the bottom. Painted once (RepaintBoundary).
class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette.current;
    return Stack(children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: Stack(fit: StackFit.expand, children: [
            Image.asset(
              p.id == 'red' ? 'assets/theme_stadium.png' : p.id == 'studio' ? 'assets/theme_studio.png' : 'assets/theme_cinema.png',
              fit: BoxFit.cover,
              cacheWidth: 1280,
              filterQuality: FilterQuality.low,
            ),
            ColoredBox(color: p.bg.withValues(alpha: p.id == 'oled' ? 0.88 : 0.58)),
            DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: const Alignment(0.7, -1.1),
                radius: 1.25,
                colors: [p.glow.withValues(alpha: 0.85), p.bg.withValues(alpha: 0)],
                stops: const [0, 1],
              ),
            ),
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(-0.9, 1.2),
                  radius: 1.1,
                  colors: [p.accent.withValues(alpha: 0.07), p.bg.withValues(alpha: 0)],
                ),
              ),
            ),
            ),
          ]),
        ),
      ),
      if (p.id == 'red')
        PositionedDirectional(
          end: 32,
          bottom: 26,
          child: IgnorePointer(
            child: Opacity(
              opacity: 0.06,
              child: Image.asset('assets/al_ahly.png', width: 210, height: 210, fit: BoxFit.contain),
            ),
          ),
        ),
      child,
    ]);
  }
}
