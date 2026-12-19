import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/models.dart';
import 'cached_image.dart';

/// Where a poster was when it was opened, so the details page can grow out
/// of it and shrink back into it on the way back.
class PosterOrigin {
  final String key;
  final Rect rect;
  final String? image;
  final Object owner;
  final DateTime at;

  /// What the card itself showed, when it isn't the poster (a wide card
  /// showing the backdrop). The flight fades from it to the poster.
  final String? startImage;
  const PosterOrigin(this.key, this.rect, this.image, this.owner, this.at, {this.startImage});
}

/// Poster to details motion. A card records its poster just before it
/// opens the item; [openItem] takes the record and the route draws a copy
/// of the poster flying between the card and the details page's poster slot.
///
/// No Flutter [Hero] on purpose: one title often sits in two rows at once,
/// and two heroes with the same tag on one page throw.
class PosterFlight {
  PosterFlight._();

  static const duration = Duration(milliseconds: 320);
  static const reverseDuration = Duration(milliseconds: 260);

  /// Details page poster slot, kept in step with DetailHeader.
  static const slotSize = Size(170, 250);
  static const slotEnd = 48.0;
  static const slotBottom = 42.0;
  static const slotMinWidth = 1050.0;

  static PosterOrigin? _last;

  /// The card whose poster is flying right now hides its own copy.
  static final flying = ValueNotifier<Object?>(null);

  static String keyOf(MediaItem item) => '${item.kind.key}:${item.id}';

  static void record(BuildContext? posterContext, MediaItem item, Object owner, {String? startImage}) {
    final box = posterContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    _last = PosterOrigin(keyOf(item), rect, item.image, owner, DateTime.now(),
        startImage: startImage == item.image ? null : startImage);
  }

  /// [record] for a card that wraps its artwork in a [PosterFlightSource]
  /// with [key].
  static void recordSource(GlobalKey key, MediaItem item, {String? startImage}) {
    final ctx = key.currentContext;
    if (ctx != null) record(ctx, item, ctx, startImage: startImage);
  }

  /// The record for [item] if it is fresh, then forgets it.
  static PosterOrigin? take(MediaItem item) {
    final o = _last;
    _last = null;
    if (o == null || o.key != keyOf(item)) return null;
    if (DateTime.now().difference(o.at) > const Duration(seconds: 1)) return null;
    return o;
  }

  /// Details header height, kept in step with DetailHeader.
  static double headerHeight(Size size) => size.width < 600
      ? (size.height * 0.78).clamp(480.0, 620.0)
      : (size.height * 0.68).clamp(420.0, 720.0);

  /// Where the poster lands on the details page, in the page's coordinates.
  /// Narrow windows have no poster slot, so the poster grows over the
  /// header and fades into it instead.
  static Rect target(Size size, TextDirection dir) {
    final h = headerHeight(size);
    if (size.width < slotMinWidth) {
      final w = math.min(size.width * 0.5, 260.0);
      final ph = w * 1.5;
      return Rect.fromLTWH((size.width - w) / 2, math.max(0, (h - ph) / 2), w, ph);
    }
    final top = h - slotBottom - slotSize.height;
    final left = dir == TextDirection.rtl ? slotEnd : size.width - slotEnd - slotSize.width;
    return Rect.fromLTWH(left, top, slotSize.width, slotSize.height);
  }

  /// Fade plus, when [origin] is known, the flying poster.
  static Route<T> route<T>(Widget page, {PosterOrigin? origin, Offset navOffset = Offset.zero}) =>
      PageRouteBuilder<T>(
        pageBuilder: (_, __, ___) => page,
        transitionDuration: origin == null ? const Duration(milliseconds: 220) : duration,
        reverseTransitionDuration: origin == null ? const Duration(milliseconds: 180) : reverseDuration,
        transitionsBuilder: (context, a, __, child) {
          final fade = FadeTransition(
              opacity: CurvedAnimation(parent: a, curve: Curves.easeOut, reverseCurve: Curves.easeIn),
              child: child);
          if (origin == null || MediaQuery.disableAnimationsOf(context)) return fade;
          return _Flight(
            animation: a,
            origin: origin.rect.shift(-navOffset),
            image: origin.image,
            startImage: origin.startImage,
            owner: origin.owner,
            child: fade,
          );
        },
      );
}

class _Flight extends StatefulWidget {
  final Animation<double> animation;
  final Rect origin;
  final String? image;
  final String? startImage;
  final Object owner;
  final Widget child;
  const _Flight(
      {required this.animation,
      required this.origin,
      required this.image,
      required this.startImage,
      required this.owner,
      required this.child});

  @override
  State<_Flight> createState() => _FlightState();
}

class _FlightState extends State<_Flight> {
  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatus);
    _onStatus(widget.animation.status);
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatus);
    if (PosterFlight.flying.value == widget.owner) PosterFlight.flying.value = null;
    super.dispose();
  }

  void _onStatus(AnimationStatus s) {
    final moving = s == AnimationStatus.forward || s == AnimationStatus.reverse;
    if (moving) {
      PosterFlight.flying.value = widget.owner;
    } else if (PosterFlight.flying.value == widget.owner) {
      PosterFlight.flying.value = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dir = Directionality.of(context);
    final end = PosterFlight.target(size, dir);
    final narrow = size.width < PosterFlight.slotMinWidth;
    return Stack(fit: StackFit.expand, children: [
      widget.child,
      AnimatedBuilder(
        animation: widget.animation,
        builder: (context, _) {
          final a = widget.animation;
          if (a.status == AnimationStatus.completed || a.status == AnimationStatus.dismissed) {
            return const SizedBox.shrink();
          }
          final reversing = a.status == AnimationStatus.reverse;
          final t = (reversing ? Curves.easeInCubic : Curves.easeOutCubic).transform(a.value);
          final r = Rect.lerp(widget.origin, end, t)!;
          // Hand over to the page's own poster at the end; without a poster
          // slot, melt into the header a little earlier.
          final fadeFrom = narrow ? 0.55 : 0.82;
          final opacity = t <= fadeFrom ? 1.0 : (1 - (t - fadeFrom) / (1 - fadeFrom)).clamp(0.0, 1.0);
          final radius = 12 + (16 - 12) * t;
          return Positioned.fromRect(
            rect: r,
            child: IgnorePointer(
              child: Opacity(
                opacity: opacity,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black.withValues(alpha: 0.45 * t),
                          blurRadius: 28,
                          offset: const Offset(0, 12)),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius),
                    child: Stack(fit: StackFit.expand, children: [
                      NetImage(widget.image, decodeWidth: 340, filterQuality: FilterQuality.medium),
                      // A wide card's backdrop melts into the poster on the way.
                      if (widget.startImage != null)
                        Opacity(
                          opacity: (1 - t * 1.6).clamp(0.0, 1.0),
                          child: NetImage(widget.startImage,
                              decodeWidth: 300, filterQuality: FilterQuality.medium),
                        ),
                    ]),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ]);
  }
}

/// Card artwork that a details page can grow out of. Hidden while its copy
/// flies. Give it a [GlobalKey] and call [PosterFlight.recordSource] with
/// that key just before opening the item.
class PosterFlightSource extends StatelessWidget {
  final Widget child;
  const PosterFlightSource({required GlobalKey key, required this.child}) : super(key: key);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Object?>(
        valueListenable: PosterFlight.flying,
        builder: (_, owner, child) => Opacity(opacity: identical(owner, context) ? 0 : 1, child: child),
        child: child,
      );
}
