import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'cached_image.dart';
import 'dominant_color.dart';

/// Billboard background.
/// - With an HD backdrop (TMDB): full-bleed image, Netflix style.
/// - Without one: provider art is usually low-res, so we blur it into an
///   ambient background and show the crisp poster as a card (Chillio style).
class ArtBackdrop extends StatefulWidget {
  final String? hd;
  final String? fallback;
  final String? poster;

  /// Optional silent preview drawn over the artwork, under the scrims.
  final Widget? video;

  const ArtBackdrop({super.key, this.hd, this.fallback, this.poster, this.video});

  @override
  State<ArtBackdrop> createState() => _ArtBackdropState();
}

class _ArtBackdropState extends State<ArtBackdrop> {
  Color? _tint;
  int _tintRequest = 0;

  @override
  void initState() {
    super.initState();
    _loadTint();
  }

  @override
  void didUpdateWidget(ArtBackdrop old) {
    super.didUpdateWidget(old);
    if (old.poster != widget.poster || old.fallback != widget.fallback || old.hd != widget.hd) {
      _tint = null;
      _loadTint();
    }
  }

  Future<void> _loadTint() async {
    final request = ++_tintRequest;
    if (widget.hd != null) return;
    final c = await DominantColor.of(widget.poster ?? widget.fallback);
    if (mounted && request == _tintRequest && c != null) setState(() => _tint = c);
  }

  @override
  Widget build(BuildContext context) {
    final hd = widget.hd;
    final fallback = widget.fallback;
    final poster = widget.poster;
    final dir = Directionality.of(context);
    final bg = kBg;
    final useHd = hd != null;
    final showBackdrop = useHd || (fallback != null && fallback != poster);
    final ambient = fallback ?? poster;

    // Apple TV style: wash the background in the poster's own colour.
    final Widget wash = AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: AlignmentDirectional.centerEnd.resolve(dir).add(const Alignment(-0.25, -0.2)),
          radius: 1.3,
          colors: [
            (_tint ?? Palette.current.glow).withValues(alpha: 0.95),
            Color.lerp(_tint ?? Palette.current.glow, bg, 0.6)!,
            bg,
          ],
          stops: const [0, 0.55, 1],
        ),
      ),
    );

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Artwork and its side scrim fade out through alpha (not by painting
          // the background colour), so the banner blends into whatever is
          // behind it — no band when the page scrolls over the app backdrop.
          ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black, Colors.black, Colors.transparent],
              stops: [0, 0.55, 1],
            ).createShader(rect),
            child: Stack(fit: StackFit.expand, children: [
              if (showBackdrop)
                // A dead provider link falls back to the poster-colour wash
                // instead of a film glyph in the middle of the billboard.
                NetImage(hd ?? fallback, alignment: Alignment.topCenter, decodeWidth: 1280,
                    filterQuality: FilterQuality.medium, maxPhysicalWidth: 1920, fallback: wash)
              else if (ambient != null)
                wash
              else
                ColoredBox(color: kSurface),
              if (widget.video case final video?) video,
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
            ]),
          ),
          // top fade under the navigation bar
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [bg.withValues(alpha: 0.45), bg.withValues(alpha: 0.0)],
                stops: const [0, 0.3],
              ),
            ),
          ),

          if (!showBackdrop && poster != null)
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
