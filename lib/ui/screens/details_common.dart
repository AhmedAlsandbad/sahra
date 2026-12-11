import 'dart:math';

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../launcher.dart';
import 'person.dart';
import '../widgets/backdrop.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/ui_kit.dart';
import '../../core/bidi.dart';
import '../widgets/mac_icons.dart';

/// Netflix-style detail header: HD backdrop, title logo, meta, actions.
class DetailHeader extends StatelessWidget {
  final String title;
  final String? backdrop;
  final String? hd;
  final String? poster;
  final String? logo;
  final List<String> meta;
  final String? plot;
  final List<Widget> actions;
  final Widget? below;

  /// Silent preview clip shown over the backdrop (see DetailPreview).
  final Widget? video;

  DetailHeader({
    super.key,
    required this.title,
    this.backdrop,
    this.hd,
    this.poster,
    this.logo,
    this.meta = const [],
    this.plot,
    this.actions = const [],
    this.below,
    this.video,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dir = Directionality.of(context);
    final compact = size.width < 600;
    final h = compact
        ? (size.height * 0.78).clamp(480.0, 620.0)
        : (size.height * 0.68).clamp(420.0, 720.0);
    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ArtBackdrop(hd: hd, fallback: backdrop, poster: poster, video: video),
          if (poster != null && hd != null && size.width >= 1050)
            PositionedDirectional(
              end: 48,
              bottom: 42,
              child: RepaintBoundary(
                child: Container(
                  width: 170,
                  height: 250,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                    boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 28, offset: Offset(0, 12))],
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: NetImage(poster, decodeWidth: 340, fallbackText: title, filterQuality: FilterQuality.medium),
                ),
              ),
            ),
          PositionedDirectional(
            start: compact ? 20 : 40,
            bottom: compact ? 24 : 36,
            width: compact ? size.width - 40 : min(620.0, size.width * 0.62),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (logo != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: compact ? 80 : 140, maxWidth: compact ? size.width - 40 : 440),
                    child: NetImage(logo,
                        fit: BoxFit.contain,
                        decodeWidth: 440,
                        filterQuality: FilterQuality.medium,
                        alignment: AlignmentDirectional.centerStart.resolve(dir)),
                  )
                else
                  BidiText(title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: (compact ? TypeScale.headline : TypeScale.display).copyWith(
                          color: kText, shadows: Palette.current.isDark ? const [Shadow(blurRadius: 24, color: Colors.black54)] : null)),
                SizedBox(height: 12),
                if (meta.isNotEmpty)
                  MetaLine(
                    fontSize: compact ? 13 : 14.5,
                    items: [
                      for (final m in meta)
                        if (m.startsWith('★ ') && double.tryParse(m.substring(2)) != null)
                          MetaItem.rating(double.parse(m.substring(2)))
                        else
                          MetaItem.text(m),
                    ],
                  ),
                if (plot != null) ...[
                  SizedBox(height: 12),
                  BidiText(plot!,
                      maxLines: compact ? 2 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: compact ? 13 : 15, height: 1.4, color: kText.withValues(alpha: 0.9))),
                ],
                SizedBox(height: compact ? 12 : 20),
                Wrap(spacing: 8, runSpacing: 8, children: actions),
                if (below != null) ...[SizedBox(height: 14), below!],
              ],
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
  PlayButton({super.key, required this.label, this.onPressed, this.progress});

  @override
  Widget build(BuildContext context) {
    return FilledButton(
      style: FilledButton.styleFrom(backgroundColor: kText, foregroundColor: kBg),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(macIcon(Icons.play_arrow_rounded), size: 28),
          SizedBox(width: 6),
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
          if (progress != null && progress! > 0 && MediaQuery.sizeOf(context).width >= 600) ...[
            SizedBox(width: 12),
            SizedBox(
              width: 60,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: progress,
                  minHeight: 4,
                  backgroundColor: kBg.withValues(alpha: 0.25),
                  color: kBg,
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
  SecondaryButton({super.key, required this.icon, required this.label, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return FilledButton.icon(
      style: FilledButton.styleFrom(
        backgroundColor: Color(0x59808080),
        foregroundColor: kText,
      ),
      onPressed: onPressed,
      icon: Icon(macIcon(icon)),
      label: Text(label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
    );
  }
}

class SectionTitle extends StatelessWidget {
  final String text;
  SectionTitle(this.text, {super.key});

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.fromLTRB(MediaQuery.sizeOf(context).width < 600 ? 18 : 40, 28,
            MediaQuery.sizeOf(context).width < 600 ? 18 : 40, 14),
        child: SectionHeader(title: text),
      );
}

/// Cast row with photos (TMDB) or a plain names line (Xtream fallback).
class CastSection extends StatelessWidget {
  final List<CastMember> cast;
  final String? fallback;
  CastSection({super.key, required this.cast, this.fallback});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    if (cast.isEmpty) {
      // Provider cast is a plain "A, B, C" string: show it as avatar chips.
      final names = (fallback ?? '')
          .split(RegExp(r'[,،]'))
          .map((n) => n.trim())
          .where((n) => n.isNotEmpty)
          .take(20)
          .toList();
      if (names.isEmpty) return SizedBox.shrink();
      final side = MediaQuery.sizeOf(context).width < 600 ? 18.0 : 40.0;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionTitle(s.cast),
        SizedBox(
          height: 124,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: side),
            itemCount: names.length,
            separatorBuilder: (_, __) => const SizedBox(width: Space.l),
            itemBuilder: (context, i) => SizedBox(
              width: 84,
              child: Column(children: [
                _InitialAvatar(name: names[i], size: 72),
                const SizedBox(height: Space.s),
                BidiText(names[i],
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TypeScale.caption.copyWith(color: kText, fontSize: 12.5)),
              ]),
            ),
          ),
        ),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(s.cast),
        SizedBox(
          height: 170,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: MediaQuery.sizeOf(context).width < 600 ? 18 : 40),
            itemCount: cast.length,
            separatorBuilder: (_, __) => SizedBox(width: 18),
            itemBuilder: (context, i) {
              final c = cast[i];
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => PersonScreen(member: c)),
                ),
                child: SizedBox(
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
                                    style: TextStyle(fontSize: 30, color: kMuted)),
                              )
                            : NetImage(c.photo, decodeWidth: 96, alignment: Alignment.topCenter),
                      ),
                    ),
                    SizedBox(height: 8),
                    Text(c.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                    if (c.character != null)
                      Text(c.character!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: kMuted, fontSize: 12)),
                  ],
                ),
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
  MoreLikeThis({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return SizedBox.shrink();
    final s = S.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(s.ar ? 'ممكن يعجبك كمان' : 'More like this'),
        SizedBox(
          height: 290,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: MediaQuery.sizeOf(context).width < 600 ? 18 : 40),
            itemCount: items.length,
            separatorBuilder: (_, __) => SizedBox(width: 16),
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
  LoadState({super.key, required this.loading, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Padding(
      padding: EdgeInsets.all(40),
      child: Center(
        child: loading
            ? CircularProgressIndicator(color: kAccent)
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(s.loadFailed, style: TextStyle(color: kMuted)),
                  SizedBox(height: 12),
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


/// Detail page shell: the back button stays pinned while the page scrolls,
/// and Esc / Backspace / the mouse "back" button also go back.
class DetailScaffold extends StatelessWidget {
  final Widget body;
  const DetailScaffold({super.key, required this.body});

  @override
  Widget build(BuildContext context) {
    void back() => Navigator.of(context).maybePop();
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): back,
        const SingleActivator(LogicalKeyboardKey.browserBack): back,
      },
      child: Focus(
        autofocus: true,
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons & kBackMouseButton != 0) back();
          },
          child: Scaffold(
            body: Stack(children: [
              Positioned.fill(child: body),
              PositionedDirectional(
                top: 16,
                start: 16,
                child: SafeArea(
                  child: Tooltip(
                    message: 'Esc',
                    child: IconButton.filledTonal(
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0xB3000000),
                        side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
                        fixedSize: const Size(46, 46),
                      ),
                      icon: Icon(macIcon(Icons.arrow_back_rounded), color: kOnMedia),
                      onPressed: back,
                    ),
                  ),
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Circular avatar with a person's initial on a colour derived from the name.
class _InitialAvatar extends StatelessWidget {
  final String name;
  final double size;
  const _InitialAvatar({required this.name, required this.size});

  static const _colors = [
    Color(0xFF3B4A6B), Color(0xFF5B3B6B), Color(0xFF2F5D5A), Color(0xFF6B4A2F),
    Color(0xFF3F5F7F), Color(0xFF6B2F3F), Color(0xFF4A5B2F), Color(0xFF2F4A6B),
  ];

  @override
  Widget build(BuildContext context) {
    var h = 0;
    for (final c in name.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    final c = _colors[h % _colors.length];
    final letter = name.isEmpty ? '?' : String.fromCharCode(name.runes.first).toUpperCase();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight,
            colors: [Color.lerp(c, Colors.white, 0.12)!, c]),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Text(letter, style: TextStyle(fontSize: size * 0.4, fontWeight: FontWeight.w700, color: kOnMedia)),
    );
  }
}
