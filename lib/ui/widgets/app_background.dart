import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../state/app_state.dart';
import 'cached_image.dart';

/// Uses library artwork beneath a dark theme tint, keeping content legible.
class AppBackground extends StatelessWidget {
  final Widget child;
  const AppBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final p = Palette.current;
    final app = AppState.instance;
    return Stack(children: [
      Positioned.fill(
        child: RepaintBoundary(
          child: ValueListenableBuilder<int>(
            valueListenable: app.catalogTick,
            builder: (context, _, __) {
              final featured = app.catalog.featured();
              final art = featured?.backdrop ?? featured?.image;
              return Stack(fit: StackFit.expand, children: [
                if (art != null) NetImage(art, decodeWidth: 1280),
                ColoredBox(color: p.bg.withValues(alpha: art == null ? 1 : (p.id == 'oled' ? 0.92 : 0.80))),
                DecoratedBox(decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: const Alignment(0.7, -1.1),
                    radius: 1.25,
                    colors: [p.glow.withValues(alpha: 0.65), p.bg.withValues(alpha: 0)],
                  ),
                )),
              ]);
            },
          ),
        ),
      ),
      if (p.id == 'red')
        PositionedDirectional(
          end: 32, bottom: 26,
          child: IgnorePointer(
            child: Image.asset('assets/al_ahly.png',
                width: 210, height: 210, fit: BoxFit.contain, cacheWidth: 420,
                opacity: const AlwaysStoppedAnimation(0.06)),
          ),
        ),
      child,
    ]);
  }
}
