import 'dart:math';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';

/// Netflix-style detail header: HD backdrop, title logo, meta, actions.
class DetailHeader extends StatelessWidget {
  final String title;
  final String? backdrop;
  final String? logo;
  final List<String> meta;
  final String? plot;
  final List<Widget> actions;
  final Widget? below;

  const DetailHeader({
    super.key,
    required this.title,
    this.backdrop,
    this.logo,
    this.meta = const [],
    this.plot,
    this.actions = const [],
    this.below,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dir = Directionality.of(context);
    final h = (size.height * 0.68).clamp(420.0, 720.0);
    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          NetImage(backdrop, alignment: Alignment.topCenter),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x330A0B10), Color(0x000A0B10), Color(0xB30A0B10), kBg],
                stops: [0, 0.3, 0.75, 1],
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.centerStart.resolve(dir),
                end: AlignmentDirectional.centerEnd.resolve(dir),
                colors: const [Color(0xF00A0B10), Color(0x000A0B10)],
                stops: const [0, 0.7],
              ),
            ),
          ),
          PositionedDirectional(
            start: 40,
            bottom: 36,
            width: min(620.0, size.width * 0.62),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (logo != null)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140, maxWidth: 440),
                    child: NetImage(logo,
                        fit: BoxFit.contain,
                        alignment: AlignmentDirectional.centerStart.resolve(dir)),
                  )
                else
                  Text(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 40,
                          fontWeight: FontWeight.w900,
                          height: 1.1,
                          shadows: [Shadow(blurRadius: 18, color: Colors.black54)])),
                const SizedBox(height: 12),
                if (meta.isNotEmpty)
                  Text(meta.join('  •  '),
                      style: const TextStyle(color: Color(0xD9FFFFFF), fontSize: 14.5)),
                if (plot != null) ...[
                  const SizedBox(height: 12),
                  Text(plot!,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15, height: 1.55, color: Color(0xE6FFFFFF))),
                ],
                const SizedBox(height: 20),
                Wrap(spacing: 12, runSpacing: 10, children: actions),
                if (below != null) ...[const SizedBox(height: 14), below!],
              ],
            ),
          ),
          PositionedDirectional(
            top: 16,
            start: 16,
            child: SafeArea(
              child: IconButton.filledTonal(
                style: IconButton.styleFrom(backgroundColor: const Color(0x80000000)),
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class PlayButton extends StatelessWidget {
  final String label;
  final VoidCallback? onPressed;
  final double? progress;
  const PlayButton({super.key, required this.label, this.onPressed, this.progress});

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: Colors.black),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.play_arrow_rounded, size: 28),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
          if (progress != null && progress! > 0) ...[
            const SizedBox(width: 12),
            SizedBox(
              width: 60,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: const Color(0x33000000),
                  color: Colors.black,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class SecondaryButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  const SecondaryButton({super.key, required this.icon, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0x59808080),
        foregroundColor: Colors.white,
      ),
      onPressed: onPressed,
      icon: Icon(icon),
      label: Text(label, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  const SectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(40, 28, 40, 14),
        child: Text(text, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
      );
}

/// Cast row with photos (TMDB) or a plain names line (Xtream fallback).
class CastSection extends StatelessWidget {
  final List<CastMember> cast;
  final String? fallback;
  const CastSection({super.key, required this.cast, this.fallback});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    if (cast.isEmpty) {
      if (fallback == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.fromLTRB(40, 20, 40, 0),
        child: Text.rich(TextSpan(children: [
          TextSpan(text: '${s.cast}: ', style: const TextStyle(color: kMuted)),
          TextSpan(text: fallback),
        ])),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(s.cast),
        SizedBox(
          height: 170,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 40),
            itemCount: cast.length,
            separatorBuilder: (_, __) => const SizedBox(width: 18),
            itemBuilder: (context, i) {
              final c = cast[i];
              return SizedBox(
                width: 96,
                child: Column(
                  children: [
                    ClipOval(
                      child: SizedBox(
                        width: 92,
                        height: 92,
                        child: c.photo == null
                            ? Container(
                                color: kSurface2,
                                alignment: Alignment.center,
                                child: Text(c.name.characters.first,
                                    style: const TextStyle(fontSize: 30, color: kMuted)),
                              )
                            : NetImage(c.photo, decodeWidth: 96, alignment: Alignment.topCenter),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(c.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    if (c.character != null)
                      Text(c.character!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kMuted, fontSize: 12)),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class MoreLikeThis extends StatelessWidget {
  final List<MediaItem> items;
  const MoreLikeThis({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final s = S.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(s.ar ? 'ممكن يعجبك كمان' : 'More like this'),
        SizedBox(
          height: 290,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 40),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 16),
            itemBuilder: (c, i) => SizedBox(
              width: 160,
              child: PosterCard(
                item: items[i],
                onTap: () => openItem(c, items[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared error / loading states.
class LoadState extends StatelessWidget {
  final bool loading;
  final VoidCallback onRetry;
  const LoadState({super.key, required this.loading, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Padding(
      padding: const EdgeInsets.all(40),
      child: Center(
        child: loading
            ? const CircularProgressIndicator(color: kAccent)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(s.loadFailed, style: const TextStyle(color: kMuted)),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: onRetry, child: Text(s.retry)),
                ],
              ),
      ),
    );
  }
}

String formatRuntime(S s, int? minutes) {
  if (minutes == null || minutes <= 0) return '';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return s.minutes(m);
  return s.ar ? '${h}س ${m}د' : '${h}h ${m}m';
}

void openRelated(BuildContext context, MediaItem item) => openItem(context, item);
