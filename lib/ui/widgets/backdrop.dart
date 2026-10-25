import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'cached_image.dart';

/// Billboard background.
/// - With an HD backdrop (TMDB): full-bleed image, Netflix style.
/// - Without one: provider art is usually low-res, so we blur it into an
///   ambient background and show the crisp poster as a card (Chillio style).
class ArtBackdrop extends StatelessWidget {
  final String? hd;
  final String? fallback;
  final String? poster;

  const ArtBackdrop({super.key, this.hd, this.fallback, this.poster});

  @override
  Widget build(BuildContext context) {
    final dir = Directionality.of(context);
    final bg = kBg;
    final useHd = hd != null;
    final ambient = fallback ?? poster;

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (useHd)
            NetImage(hd, alignment: Alignment.topCenter)
          else if (ambient != null) ...[
            ImageFiltered(
              imageFilter: ui.ImageFilter.blur(sigmaX: 38, sigmaY: 38, tileMode: TileMode.clamp),
              child: NetImage(ambient, decodeWidth: 240),
            ),
            ColoredBox(color: bg.withValues(alpha: 0.45)),
          ] else
            ColoredBox(color: kSurface),

          // bottom fade
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [bg.withValues(alpha: 0.25), bg.withValues(alpha: 0.0), bg.withValues(alpha: 0.55), bg],
                stops: const [0, 0.3, 0.74, 1],
              ),
            ),
          ),
          // side fade behind the text
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart.resolve(dir),
                end: AlignmentDirectional.centerEnd.resolve(dir),
                colors: [bg.withValues(alpha: 0.92), bg.withValues(alpha: 0.0)],
                stops: const [0, 0.68],
              ),
            ),
          ),

          if (!useHd && poster != null)
            LayoutBuilder(builder: (context, c) {
              final h = c.maxHeight * 0.68;
              return Align(
                alignment: AlignmentDirectional.centerEnd.resolve(dir),
                child: Padding(
                  padding: EdgeInsetsDirectional.only(end: c.maxWidth * 0.07, bottom: c.maxHeight * 0.04),
                  child: Container(
                    height: h,
                    width: h * 2 / 3,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: const [BoxShadow(color: Color(0xAA000000), blurRadius: 40, offset: Offset(0, 18))],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: NetImage(poster, decodeWidth: h * 2 / 3),
                    ),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}
