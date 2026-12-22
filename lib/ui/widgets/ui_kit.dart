import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import 'mac_icons.dart';

/// One piece of a "2024 · ★ 8.1 · 4K · Drama" line.
class MetaItem {
  final String text;
  final bool rating;
  final bool badge;
  const MetaItem._(this.text, {this.rating = false, this.badge = false});
  factory MetaItem.text(String t) => MetaItem._(t);
  factory MetaItem.rating(double r, {int? votes}) =>
      MetaItem._(votes != null && votes > 0 ? '${r.toStringAsFixed(1)} (${formatVoteCount(votes)})' : r.toStringAsFixed(1), rating: true);
  factory MetaItem.badge(String t) => MetaItem._(t, badge: true);
}

/// 812 -> "812", 12400 -> "12k", 1500000 -> "1.5M".
String formatVoteCount(int n) {
  if (n >= 1000000) {
    final v = n / 1000000;
    return '${v >= 10 ? v.round() : v.toStringAsFixed(1)}M';
  }
  if (n >= 1000) {
    final v = n / 1000;
    return '${v >= 100 ? v.round() : v.toStringAsFixed(v.truncateToDouble() == v ? 0 : 1)}k';
  }
  return '$n';
}

/// Metadata row: rating with a star, plain facts separated by dots, and small
/// outlined badges (4K / HD).
class MetaLine extends StatelessWidget {
  final List<MetaItem> items;
  final double fontSize;
  const MetaLine({super.key, required this.items, this.fontSize = 14});

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: fontSize, color: kText.withValues(alpha: 0.82), fontWeight: FontWeight.w600);
    final children = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      if (i > 0 && !it.badge && !items[i - 1].badge) {
        children.add(Text('·', style: style.copyWith(color: kMuted)));
      }
      if (it.rating) {
        children.add(Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.star_rounded, size: fontSize + 3, color: kAccent),
          const SizedBox(width: 3),
          Text(it.text, style: style.copyWith(color: kText, fontWeight: FontWeight.w700)),
        ]));
      } else if (it.badge) {
        children.add(Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5),
            border: Border.all(color: kText.withValues(alpha: 0.45)),
          ),
          child: Text(it.text, style: style.copyWith(fontSize: fontSize - 2.5, fontWeight: FontWeight.w700, letterSpacing: 0.4)),
        ));
      } else {
        // Wrap gives children at most its own width, so long genre lists
        // ellipsize instead of overflowing.
        children.add(Text(it.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style));
      }
    }
    return Wrap(
      spacing: Space.s,
      runSpacing: Space.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

/// Translucent "glass" button for use over artwork.
class GlassButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  const GlassButton({super.key, required this.icon, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: kFg.withValues(alpha: Palette.current.isDark ? 0.16 : 0.08),
        foregroundColor: kText,
        minimumSize: const Size(0, 50),
        side: BorderSide(color: kFg.withValues(alpha: Palette.current.isDark ? 0.22 : 0.12)),
      ),
      onPressed: onPressed,
      icon: Icon(macIcon(icon)),
      label: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
    );
  }
}

/// Small frosted panel (blur kept to small areas for performance).
class Glass extends StatelessWidget {
  final Widget child;
  final BorderRadius radius;
  final EdgeInsetsGeometry padding;
  final double opacity;
  const Glass({
    super.key,
    required this.child,
    this.radius = const BorderRadius.all(Radius.circular(Radii.l)),
    this.padding = EdgeInsets.zero,
    this.opacity = 0.55,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: kSurface.withValues(alpha: opacity),
            borderRadius: radius,
            border: Border.all(color: kFg.withValues(alpha: 0.10)),
          ),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

/// Red "LIVE" pill.
class LiveBadge extends StatelessWidget {
  final String label;
  const LiveBadge({super.key, this.label = 'LIVE'});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: kLive, borderRadius: BorderRadius.circular(5)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: kOnLive, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text(label, style: TextStyle(color: kOnLive, fontSize: 10.5, fontWeight: FontWeight.w700, letterSpacing: 0.6)),
      ]),
    );
  }
}

/// Friendly empty / error state: a soft glowing icon, a title, a hint and
/// an optional action.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;
  const EmptyState({super.key, required this.icon, required this.title, this.message, this.action});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [kAccent.withValues(alpha: 0.22), kAccent.withValues(alpha: 0.0)]),
              ),
              child: Center(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: kSurface2,
                    border: Border.all(color: kStroke),
                  ),
                  child: Icon(macIcon(icon), size: 30, color: kAccent),
                ),
              ),
            ),
            const SizedBox(height: Space.l),
            Text(title, textAlign: TextAlign.center, style: TypeScale.title.copyWith(color: kText)),
            if (message != null) ...[
              const SizedBox(height: Space.s),
              Text(message!, textAlign: TextAlign.center, style: TypeScale.body.copyWith(color: kMuted)),
            ],
            if (action != null) ...[const SizedBox(height: Space.xl), action!],
          ]),
        ),
      ),
    );
  }
}

/// Shimmering placeholder used instead of spinners while content loads.
class Skeleton extends StatefulWidget {
  final double? width;
  final double? height;
  final BorderRadius radius;
  const Skeleton({super.key, this.width, this.height, this.radius = const BorderRadius.all(Radius.circular(Radii.m))});

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = kSurface2;
    final hi = Color.lerp(kSurface2, kFg, 0.06)!;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value * 2 - 0.5;
          return Container(
            width: widget.width,
            height: widget.height,
            decoration: BoxDecoration(
              borderRadius: widget.radius,
              gradient: LinearGradient(
                begin: Alignment(-1 + t * 2, 0),
                end: Alignment(t * 2, 0),
                colors: [base, hi, base],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Section header for shelves: title with an accent tick and optional count.
class SectionHeader extends StatelessWidget {
  final String title;
  final int? count;
  final bool compact;
  const SectionHeader({super.key, required this.title, this.count, this.compact = false});

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      Container(
        width: 4,
        height: compact ? 16 : 20,
        decoration: BoxDecoration(color: kAccent, borderRadius: BorderRadius.circular(2)),
      ),
      const SizedBox(width: Space.s + 2),
      Flexible(
        child: Text(title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: (compact ? TypeScale.titleSmall.copyWith(fontSize: 17) : TypeScale.title).copyWith(color: kText)),
      ),
      if (count != null && count! > 0) ...[
        const SizedBox(width: Space.s),
        Text('$count', style: TypeScale.caption.copyWith(color: kMuted)),
      ],
    ]);
  }
}

/// Same server + username already saved: say so instead of a mystery
/// duplicate; continuing updates its password and switches to it.
/// Shared by the manual form and QR add so both warn identically.
Future<bool?> askDuplicatePlaylist(BuildContext context, String name) {
  final ar = S.of(context).ar;
  return showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.playlist_add_check_rounded),
      title: Text(ar ? 'القائمة دي موجودة أصلًا' : 'This playlist is already saved'),
      content: Text(ar
          ? '«$name» بنفس السيرفر واسم المستخدم موجودة. لو كملت، سهرة هتحدّث كلمة المرور وتنقلك ليها بدل ما تعمل نسخة تانية.'
          : '"$name" with the same server and username already exists. Continuing updates its password and switches to it instead of adding a duplicate.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ar ? 'إلغاء' : 'Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ar ? 'حدّث وكمّل' : 'Update and continue')),
      ],
    ),
  );
}
