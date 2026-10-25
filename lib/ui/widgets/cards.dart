import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import 'cached_image.dart';

/// Hover-scale wrapper for desktop pointer UX.
class Hoverable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final BorderRadius radius;
  const Hoverable({super.key, required this.child, required this.onTap, required this.radius});

  @override
  State<Hoverable> createState() => _HoverableState();
}

class _HoverableState extends State<Hoverable> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedScale(
          scale: _hover ? 1.04 : 1,
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              borderRadius: widget.radius,
              boxShadow: _hover
                  ? [BoxShadow(color: kAccent.withValues(alpha: 0.25), blurRadius: 18)]
                  : const [],
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class PosterCard extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  final double? progress;
  const PosterCard({super.key, required this.item, required this.onTap, this.progress});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Hoverable(
            onTap: onTap,
            radius: radius,
            child: ClipRRect(
              borderRadius: radius,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NetImage(item.image, decodeWidth: 200, fallbackText: item.name),
                  if (item.rating > 0)
                    PositionedDirectional(
                      top: 8,
                      start: 8,
                      child: _Badge(text: '★ ${item.rating.toStringAsFixed(1)}'),
                    ),
                  if (progress != null && progress! > 0)
                    Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(progress!)),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
        if (item.year != null)
          Text(item.year!, style: const TextStyle(color: kMuted, fontSize: 12)),
      ],
    );
  }
}

class ChannelCard extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  const ChannelCard({super.key, required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    return Hoverable(
      onTap: onTap,
      radius: radius,
      child: Container(
        decoration: BoxDecoration(color: kSurface2, borderRadius: radius),
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Expanded(
              child: NetImage(item.image,
                  fit: BoxFit.contain, decodeWidth: 160, fallbackText: item.name),
            ),
            const SizedBox(height: 8),
            Text(item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

/// Landscape card used in the "Continue watching" row.
class ContinueCard extends StatelessWidget {
  final ProgressEntry entry;
  final VoidCallback onTap;
  const ContinueCard({super.key, required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final radius = BorderRadius.circular(12);
    final sub = [
      if (entry.season != null && entry.episode != null) s.se(entry.season!, entry.episode!),
      if (entry.queued) s.nextEpisode else if (entry.durationMs > 0) s.minutesLeft(entry.minutesLeft),
    ].join(' · ');
    return SizedBox(
      width: 290,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Hoverable(
              onTap: onTap,
              radius: radius,
              child: ClipRRect(
                borderRadius: radius,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetImage(entry.image, decodeWidth: 300, fallbackText: entry.title),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xCC000000)],
                          stops: [0.5, 1],
                        ),
                      ),
                    ),
                    const Center(
                      child: CircleAvatar(
                        radius: 22,
                        backgroundColor: Color(0x99000000),
                        child: Icon(Icons.play_arrow_rounded, color: Colors.white, size: 30),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: ProgressBar(entry.fraction),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          Text(sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: kMuted, fontSize: 12.5)),
        ],
      ),
    );
  }
}

class ProgressBar extends StatelessWidget {
  final double value;
  const ProgressBar(this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 4,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0x66FFFFFF)),
          FractionallySizedBox(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: value.clamp(0.0, 1.0),
            child: const ColoredBox(color: kAccent),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;
  const _Badge({required this.text});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xB3000000),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(text,
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: kAccent)),
    );
  }
}

/// Section title + horizontal list with Netflix-style arrow paging on desktop.
class ShelfRow extends StatefulWidget {
  final String title;
  final double height;
  final int count;
  final double itemWidth;
  final IndexedWidgetBuilder builder;

  const ShelfRow({
    super.key,
    required this.title,
    required this.count,
    required this.builder,
    this.height = 290,
    this.itemWidth = 160,
  });

  @override
  State<ShelfRow> createState() => _ShelfRowState();
}

class _ShelfRowState extends State<ShelfRow> {
  final _ctrl = ScrollController();
  bool _hover = false;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _page(int dir) {
    if (!_ctrl.hasClients) return;
    final pos = _ctrl.position;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // In RTL the list's scroll axis is reversed visually.
    final delta = pos.viewportDimension * 0.85 * dir * (rtl ? -1 : 1);
    final target = (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    _ctrl.animateTo(target, duration: const Duration(milliseconds: 450), curve: Curves.easeOutCubic);
  }

  Widget _arrow(IconData icon, int dir, {required bool left}) => Positioned(
        left: left ? 0 : null,
        right: left ? null : 0,
        top: 0,
        bottom: 30,
        child: AnimatedOpacity(
          opacity: _hover ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: IgnorePointer(
            ignoring: !_hover,
            child: Material(
              color: const Color(0x99000000),
              child: InkWell(
                onTap: () => _page(dir),
                child: SizedBox(width: 44, child: Icon(icon, size: 34, color: Colors.white)),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (widget.count == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(widget.title,
                style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 12),
          MouseRegion(
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: SizedBox(
              height: widget.height,
              child: Stack(
                children: [
                  ListView.separated(
                    controller: _ctrl,
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 6),
                    itemCount: widget.count,
                    separatorBuilder: (_, __) => const SizedBox(width: 16),
                    itemBuilder: (c, i) =>
                        SizedBox(width: widget.itemWidth, child: widget.builder(c, i)),
                  ),
                  // Physical left / right arrows regardless of text direction.
                  _arrow(Icons.chevron_left_rounded, -1, left: true),
                  _arrow(Icons.chevron_right_rounded, 1, left: false),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
