import 'dart:math';

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/catalog_repo.dart' show SortMode;
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import 'person.dart';
import '../widgets/backdrop.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/ui_kit.dart';
import '../../core/bidi.dart';
import '../widgets/mac_icons.dart';
import '../widgets/poster_flight.dart';

/// Netflix-style detail header: HD backdrop, title logo, meta, actions.
class DetailHeader extends StatelessWidget {
  /// Narrowest window that has room for [side] beside the text and poster.
  static const sideMinWidth = 1360.0;

  /// Whether [plot] fits in the header's plot lines, so the About section
  /// below doesn't need to repeat it.
  static bool plotFits(BuildContext context, String plot) {
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 600;
    final width = compact ? size.width - 40 : min(620.0, size.width * 0.62);
    final tp = TextPainter(
      // Same font as the header's Text, which takes the theme's body style.
      text: TextSpan(
          text: plot,
          style: (Theme.of(context).textTheme.bodyMedium ?? const TextStyle())
              .merge(TextStyle(fontSize: compact ? 13 : 15, height: 1.4))),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: compact ? 2 : 4,
    )..layout(maxWidth: width);
    final fits = !tp.didExceedMaxLines;
    tp.dispose();
    return fits;
  }

  final String title;
  final String? backdrop;
  final String? hd;
  final String? poster;
  final String? logo;
  final List<MetaItem> meta;
  final String? tagline;
  final String? plot;
  final List<Widget> actions;
  final Widget? below;

  /// Silent preview clip shown over the backdrop (see DetailPreview).
  final Widget? video;

  /// Wide windows only: shown on the right of the header, next to the
  /// poster (for example a few titles like this one).
  final Widget? side;

  DetailHeader({
    super.key,
    required this.title,
    this.backdrop,
    this.hd,
    this.poster,
    this.logo,
    this.meta = const [],
    this.tagline,
    this.plot,
    this.actions = const [],
    this.below,
    this.video,
    this.side,
  });

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final dir = Directionality.of(context);
    final compact = size.width < 600;
    final h = PosterFlight.headerHeight(size);
    final showPoster = poster != null && hd != null && size.width >= PosterFlight.slotMinWidth;
    return SizedBox(
      height: h,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ArtBackdrop(hd: hd, fallback: backdrop, poster: poster, video: video),
          if (showPoster)
            PositionedDirectional(
              end: PosterFlight.slotEnd,
              bottom: PosterFlight.slotBottom,
              child: RepaintBoundary(
                child: Container(
                  width: PosterFlight.slotSize.width,
                  height: PosterFlight.slotSize.height,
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
          if (side != null && size.width >= sideMinWidth)
            PositionedDirectional(
              end: showPoster
                  ? PosterFlight.slotEnd + PosterFlight.slotSize.width + 28
                  : PosterFlight.slotEnd,
              bottom: PosterFlight.slotBottom,
              child: side!,
            ),
          PositionedDirectional(
            start: compact ? 20 : 40,
            bottom: compact ? 24 : 36,
            width: compact ? size.width - 40 : min(620.0, size.width * 0.62),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Reserved title/logo slot: the TMDB logo arriving late swaps
                // into the same box instead of pushing meta/actions down.
                SizedBox(
                  height: compact ? 68 : 104,
                  child: Align(
                    alignment: AlignmentDirectional.bottomStart,
                    child: logo != null
                        ? ConstrainedBox(
                            constraints: BoxConstraints(
                                maxHeight: compact ? 68 : 104,
                                maxWidth: compact ? size.width - 40 : 440),
                            child: NetImage(logo,
                                fit: BoxFit.contain,
                                decodeWidth: 440,
                                filterQuality: FilterQuality.medium,
                                alignment: AlignmentDirectional.centerStart.resolve(dir)),
                          )
                        : BidiText(title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: (compact ? TypeScale.headline : TypeScale.display).copyWith(
                                color: kText,
                                shadows: Palette.current.isDark
                                    ? const [Shadow(blurRadius: 24, color: Colors.black54)]
                                    : null)),
                  ),
                ),
                if (tagline != null && tagline!.isNotEmpty) ...[
                  SizedBox(height: 8),
                  BidiText(tagline!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: compact ? 13 : 15,
                          fontStyle: FontStyle.italic,
                          color: kText.withValues(alpha: 0.85))),
                ],
                SizedBox(height: 12),
                if (meta.isNotEmpty)
                  MetaLine(fontSize: compact ? 13 : 14.5, items: meta),
                if (plot != null) ...[
                  SizedBox(height: 12),
                  BidiText(plot!,
                      maxLines: compact ? 2 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: compact ? 13 : 15, height: 1.4, color: kText.withValues(alpha: 0.9))),
                ],
                SizedBox(height: compact ? 12 : 20),
                Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
                if (below != null) ...[SizedBox(height: 14), below!],
              ],
            ),
          ),
        ],
      ),
    );
  }
}


/// Circular glass icon action with a caption underneath (Netflix-style
/// My List / Rate / Watched / Trailer next to the dominant Play button).
class CircleActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool active;
  const CircleActionButton({super.key, required this.icon, required this.label, this.onPressed, this.active = false});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: SizedBox(
        width: 64,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Material(
            color: active
                ? kAccent.withValues(alpha: 0.22)
                : kFg.withValues(alpha: Palette.current.isDark ? 0.16 : 0.08),
            shape: CircleBorder(
              side: BorderSide(
                  color: active
                      ? kAccent.withValues(alpha: 0.65)
                      : kFg.withValues(alpha: Palette.current.isDark ? 0.28 : 0.16)),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: SizedBox(
                width: 48,
                height: 48,
                child: Icon(macIcon(icon), size: 23, color: active ? kAccent : kText),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: kText.withValues(alpha: 0.88))),
        ]),
      ),
    );
  }
}

/// One label/value pair in the About fact grid.
class DetailFact {
  final String label;
  final String value;
  const DetailFact(this.label, this.value);
}

/// "About this title": expandable synopsis + fact grid (director, genres,
/// language, status, network, dates, rating…). Empty facts are skipped by
/// the caller; the whole section hides when there is nothing to show.
class AboutSection extends StatefulWidget {
  final String title;
  final String? synopsis;
  final List<DetailFact> facts;
  const AboutSection({super.key, required this.title, this.synopsis, this.facts = const []});

  @override
  State<AboutSection> createState() => _AboutSectionState();
}

class _AboutSectionState extends State<AboutSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final synopsis = widget.synopsis?.trim();
    final facts = widget.facts.where((f) => f.value.trim().isNotEmpty).toList();
    if ((synopsis == null || synopsis.isEmpty) && facts.isEmpty) return const SizedBox.shrink();
    final side = MediaQuery.sizeOf(context).width < 600 ? 18.0 : 40.0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SectionTitle(widget.title),
      Padding(
        padding: EdgeInsets.symmetric(horizontal: side),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (synopsis != null && synopsis.isNotEmpty) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: BidiText(synopsis,
                  maxLines: _expanded ? null : 3,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14.5, height: 1.55, color: kText.withValues(alpha: 0.92))),
            ),
            if (synopsis.length > 220)
              TextButton(
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? (s.ar ? 'أقل' : 'Show less') : (s.ar ? 'المزيد' : 'More')),
              ),
            const SizedBox(height: 10),
          ],
          if (facts.isNotEmpty)
            LayoutBuilder(builder: (context, c) {
              final cols = c.maxWidth >= 980 ? 4 : c.maxWidth >= 640 ? 3 : 2;
              final w = (c.maxWidth - (cols - 1) * 24) / cols;
              return Wrap(spacing: 24, runSpacing: 18, children: [
                for (final f in facts)
                  SizedBox(
                    width: w,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(f.label.toUpperCase(),
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.8,
                              color: kMuted)),
                      const SizedBox(height: 4),
                      BidiText(f.value,
                          style: TextStyle(fontSize: 14, height: 1.35, color: kText.withValues(alpha: 0.94))),
                    ]),
                  ),
              ]);
            }),
        ]),
      ),
    ]);
  }
}

/// Human language name for a TMDB original_language code.
String languageLabel(String? code, {required bool ar}) {
  if (code == null || code.isEmpty) return '';
  const names = {
    'ar': ('العربية', 'Arabic'), 'en': ('الإنجليزية', 'English'),
    'fr': ('الفرنسية', 'French'), 'es': ('الإسبانية', 'Spanish'),
    'de': ('الألمانية', 'German'), 'it': ('الإيطالية', 'Italian'),
    'tr': ('التركية', 'Turkish'), 'hi': ('الهندية', 'Hindi'),
    'ur': ('الأردية', 'Urdu'), 'fa': ('الفارسية', 'Persian'),
    'ko': ('الكورية', 'Korean'), 'ja': ('اليابانية', 'Japanese'),
    'zh': ('الصينية', 'Chinese'), 'ru': ('الروسية', 'Russian'),
    'pt': ('البرتغالية', 'Portuguese'), 'nl': ('الهولندية', 'Dutch'),
    'sv': ('السويدية', 'Swedish'), 'da': ('الدنماركية', 'Danish'),
    'no': ('النرويجية', 'Norwegian'), 'pl': ('البولندية', 'Polish'),
  };
  final n = names[code.toLowerCase()];
  return n == null ? code.toUpperCase() : (ar ? n.$1 : n.$2);
}

/// Localized TMDB status ("Returning Series", "Ended", "Released"…).
String statusLabel(String? status, {required bool ar}) {
  if (status == null || status.isEmpty) return '';
  if (!ar) return status;
  return switch (status) {
    'Returning Series' => 'مسلسل مستمر',
    'Ended' => 'انتهى',
    'Canceled' || 'Cancelled' => 'اتلغى',
    'In Production' => 'قيد الإنتاج',
    'Planned' => 'مخطط له',
    'Pilot' => 'حلقة تجريبية',
    'Released' => 'صدر',
    'Post Production' => 'ما بعد الإنتاج',
    'Rumored' => 'غير مؤكد',
    _ => status,
  };
}

final _codecToken = RegExp(r'\b(HEVC|H\.?265|X265|H\.?264|X264|AV1|VP9)\b', caseSensitive: false);
final _fpsToken = RegExp(r'\b([2-6]0)\s?FPS\b', caseSensitive: false);

/// Codec / container / language tokens describing one version copy, e.g.
/// "HEVC · MKV · AR" — shown under the quality chip and in its tooltip.
String versionTokens(MediaItem v) {
  final parts = <String>[];
  final codec = _codecToken.firstMatch(v.name)?.group(1)?.toUpperCase().replaceAll('.', '');
  if (codec != null) parts.add(codec == 'H265' || codec == 'X265' ? 'HEVC' : codec);
  final ext = v.ext?.trim().toUpperCase();
  if (ext != null && ext.isNotEmpty) parts.add(ext);
  final fps = _fpsToken.firstMatch(v.name)?.group(1);
  if (fps != null) parts.add('${fps}FPS');
  // Language tags only count when they are not the quality prefix noise:
  // require a separator or bracket around short codes.
  final lang = RegExp(r'(?:^|[\[\(|\-_: ])(ARABIC|ENGLISH|FRENCH|SPANISH|TURKISH|HINDI|MULTI|DUBBED|SUBBED|AR|EN|FR|ES|TR)(?:$|[\]\)|\-_: ])',
          caseSensitive: false)
      .firstMatch(v.name)
      ?.group(1)
      ?.toUpperCase();
  if (lang != null && !parts.contains(lang)) parts.add(lang);
  return parts.join(' · ');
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

  /// TMDB still loading and nothing to show yet: skeleton circles instead
  /// of the section popping in late (Skeleton honors reduced motion).
  final bool loading;
  CastSection({super.key, required this.cast, this.fallback, this.loading = false});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    if (cast.isEmpty && loading && (fallback == null || fallback!.trim().isEmpty)) {
      final side = MediaQuery.sizeOf(context).width < 600 ? 18.0 : 40.0;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SectionTitle(s.cast),
        SizedBox(
          height: 124,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: side),
            itemCount: 8,
            separatorBuilder: (_, __) => const SizedBox(width: Space.l),
            itemBuilder: (_, __) => const SizedBox(
              width: 84,
              child: Column(children: [
                Skeleton(width: 72, height: 72, radius: BorderRadius.all(Radius.circular(36))),
                SizedBox(height: Space.s),
                Skeleton(width: 64, height: 12),
              ]),
            ),
          ),
        ),
      ]);
    }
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
            itemBuilder: (context, i) => InkWell(
              borderRadius: BorderRadius.circular(12),
              // No TMDB id for provider cast: tapping searches the library
              // for that name instead of dead-ending.
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => _NameSearchScreen(name: names[i])),
              ),
              child: SizedBox(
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

/// Catalog fallback for More Like This when TMDB recommendations are
/// missing/off: same-category + same-genre titles, best rated first.
/// Call from a prepare/load phase, never from build().
List<MediaItem> catalogRelated(MediaItem item, {String? genreHint, int limit = 18}) {
  final app = AppState.instance;
  final full = app.catalog.item(item.kind, item.id) ?? item;
  final genres = (genreHint ?? full.genre ?? '')
      .split(RegExp(r'[,/،]'))
      .map((g) => g.trim().toLowerCase())
      .where((g) => g.isNotEmpty)
      .toSet();
  final seen = <String>{full.dedupeKey};
  final scored = <(double, MediaItem)>[];
  void consider(List<MediaItem> pool, double base) {
    for (final m in pool) {
      if (m.id == full.id || !seen.add(m.dedupeKey)) continue;
      var score = base + (m.hasRating ? m.rating : 0);
      final g = (m.genre ?? '').toLowerCase();
      if (genres.isNotEmpty && genres.any(g.contains)) score += 6;
      if (full.categoryId != null && m.categoryId == full.categoryId) score += 4;
      scored.add((score, m));
    }
  }

  if (full.categoryId != null) {
    consider(
        app.catalog.items(full.kind,
            categoryId: full.categoryId, sort: SortMode.rating, limit: 80),
        2);
  }
  consider(app.catalog.items(full.kind, sort: SortMode.rating, limit: 160), 0);
  scored.sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final e in scored.take(limit)) e.$2];
}

/// Merge TMDB recommendations with the catalog fallback so the row is
/// rich when TMDB knows the title and never empty when the catalog has
/// candidates.
List<MediaItem> mergeRelated(List<MediaItem> tmdb, List<MediaItem> fallback,
    {int limit = 18}) {
  final seen = <String>{};
  final out = <MediaItem>[];
  for (final m in [...tmdb, ...fallback]) {
    if (seen.add(m.dedupeKey)) out.add(m);
    if (out.length >= limit) break;
  }
  return out;
}

/// Netflix-style More Like This: 16:9 backdrop cards with title, meta,
/// two plot lines and a hover My List button.
/// A few titles like this one, on the right of a wide details header.
class SimilarPanel extends StatelessWidget {
  final List<MediaItem> items;
  const SimilarPanel({super.key, required this.items});

  static const count = 3;

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    return Column(
      key: const ValueKey('similar-panel'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(s.ar ? 'ممكن يعجبك كمان' : 'More like this',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: kText.withValues(alpha: 0.9),
                shadows: const [Shadow(blurRadius: 12, color: Colors.black54)])),
        const SizedBox(height: 10),
        Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < items.length && i < count; i++) ...[
            if (i > 0) const SizedBox(width: 12),
            SizedBox(
              key: ValueKey('similar:${items[i].kind.key}:${items[i].id}'),
              width: 112,
              height: 206,
              child: PosterCard(item: items[i], decodeWidth: 120, onTap: () => openItem(context, items[i])),
            ),
          ],
        ]),
      ],
    );
  }
}

class MoreLikeThis extends StatelessWidget {
  final List<MediaItem> items;

  /// TMDB still loading and no fallback yet: skeleton cards.
  final bool loading;
  MoreLikeThis({super.key, required this.items, this.loading = false});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final side = MediaQuery.sizeOf(context).width < 600 ? 18.0 : 40.0;
    if (items.isEmpty && !loading) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(s.ar ? 'ممكن يعجبك كمان' : 'More like this'),
        SizedBox(
          height: 252,
          child: items.isEmpty
              ? ListView.separated(
                  scrollDirection: Axis.horizontal,
                  physics: const NeverScrollableScrollPhysics(),
                  padding: EdgeInsets.symmetric(horizontal: side),
                  itemCount: 5,
                  separatorBuilder: (_, __) => const SizedBox(width: 16),
                  itemBuilder: (_, __) => const SizedBox(
                    width: 300,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Skeleton(width: 300, height: 169),
                      SizedBox(height: 10),
                      Skeleton(width: 180, height: 14),
                      SizedBox(height: 8),
                      Skeleton(width: 240, height: 12),
                    ]),
                  ),
                )
              : ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: side),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 16),
                  itemBuilder: (c, i) => _RelatedCard(
                      key: ValueKey('related:${items[i].kind.key}:${items[i].id}'), item: items[i]),
                ),
        ),
      ],
    );
  }
}

class _RelatedCard extends StatefulWidget {
  final MediaItem item;
  const _RelatedCard({super.key, required this.item});

  @override
  State<_RelatedCard> createState() => _RelatedCardState();
}

class _RelatedCardState extends State<_RelatedCard> {
  final app = AppState.instance;
  final _artKey = GlobalKey();
  bool _hover = false;
  bool _focusWithin = false;

  void _open() {
    final it = widget.item;
    PosterFlight.recordSource(_artKey, it, startImage: it.backdrop ?? it.image);
    openItem(context, it);
  }
  late bool _fav = app.catalog.isFavorite(widget.item.kind, widget.item.id);

  @override
  void initState() {
    super.initState();
    app.progressTick.addListener(_onProgressTick);
  }

  @override
  void dispose() {
    app.progressTick.removeListener(_onProgressTick);
    super.dispose();
  }

  /// My List may have been toggled elsewhere: refresh the cached state.
  void _onProgressTick() {
    if (!mounted) return;
    final on = app.catalog.isFavorite(widget.item.kind, widget.item.id);
    if (on != _fav) setState(() => _fav = on);
  }

  @override
  void didUpdateWidget(_RelatedCard old) {
    super.didUpdateWidget(old);
    // A reused slot now showing another title must not keep the previous
    // title's My List state.
    if (old.item.kind != widget.item.kind || old.item.id != widget.item.id) {
      _fav = app.catalog.isFavorite(widget.item.kind, widget.item.id);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final it = widget.item;
    final meta = [
      if (it.year != null) it.year!,
      if (it.hasRating) '★ ${it.rating.toStringAsFixed(1)}',
      if ((it.genre ?? '').isNotEmpty) it.genre!.split(RegExp(r'[,/،]')).first.trim(),
    ].join(' · ');
    final favVisible = _hover || _focusWithin || _fav;
    return Focus(
      canRequestFocus: false,
      onFocusChange: (focused) => setState(() => _focusWithin = focused),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: SizedBox(
          width: 300,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Stack(children: [
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _open,
                child: PosterFlightSource(
                  key: _artKey,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      width: 300,
                      height: 169,
                      child: NetImage(it.backdrop ?? it.image,
                          key: ValueKey('related-art:${it.kind.key}:${it.id}:${it.backdrop ?? it.image}'),
                          decodeWidth: 300,
                          fallbackText: it.title),
                    ),
                  ),
                ),
              ),
              PositionedDirectional(
                top: 8,
                end: 8,
                child: ExcludeSemantics(
                  excluding: !favVisible,
                  child: ExcludeFocus(
                    excluding: !favVisible,
                    child: IgnorePointer(
                      ignoring: !favVisible,
                      child: AnimatedOpacity(
                        opacity: favVisible ? 1 : 0,
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 150),
                        child: Tooltip(
                          message: _fav ? s.removeFav : s.addFav,
                          child: IconButton.filledTonal(
                            style: IconButton.styleFrom(
                              backgroundColor: const Color(0xB3000000),
                              side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
                              fixedSize: const Size(38, 38),
                            ),
                            icon: Icon(_fav ? Icons.check_rounded : Icons.add_rounded,
                                color: _fav ? kAccent : kOnMedia, size: 20),
                            onPressed: () =>
                                setState(() => _fav = app.toggleMyList(it.kind, it.id)),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            InkWell(
              onTap: _open,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                BidiText(it.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                if (meta.isNotEmpty)
                  Text(meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: kMuted)),
                if ((it.plot ?? '').trim().isNotEmpty)
                  BidiText(it.plot!.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5, height: 1.35, color: kText.withValues(alpha: 0.78))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Library search for a provider-cast name (no TMDB id to open a person
/// page with): results grid reusing the catalog FTS search.
class _NameSearchScreen extends StatelessWidget {
  final String name;
  const _NameSearchScreen({required this.name});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final results = AppState.instance.catalog
        .search(name, limit: 60)
        .where((m) => m.kind != MediaKind.live)
        .toList();
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: BidiText(name)),
      body: results.isEmpty
          ? Center(
              child: Text(
                  s.ar
                      ? 'مفيش نتائج في اشتراكك عن الاسم ده'
                      : 'No results in your library for this name',
                  style: TextStyle(color: kMuted)))
          : GridView.builder(
              padding: const EdgeInsets.fromLTRB(40, 16, 40, 60),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 180,
                  mainAxisExtent: 300,
                  crossAxisSpacing: 16,
                  mainAxisSpacing: 20),
              itemCount: results.length,
              itemBuilder: (c, i) => PosterCard(
                  key: ValueKey('name-search:${results[i].kind.key}:${results[i].id}'),
                  item: results[i],
                  onTap: () => openItem(c, results[i])),
            ),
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
/// Esc / Backspace / the mouse "back" button also go back, and once the
/// hero scrolls past a sticky mini-header (title + Play + My List) slides
/// in so the primary actions are never lost (Apple TV / Netflix style).
class DetailScaffold extends StatefulWidget {
  final Widget body;

  /// Scroll controller of [body]'s CustomScrollView; enables the sticky bar.
  final ScrollController? controller;
  final String? stickyTitle;
  final String? stickyLogo;
  final String? stickyPlayLabel;
  final VoidCallback? onStickyPlay;
  final bool stickyFav;
  final VoidCallback? onStickyFav;
  const DetailScaffold({
    super.key,
    required this.body,
    this.controller,
    this.stickyTitle,
    this.stickyLogo,
    this.stickyPlayLabel,
    this.onStickyPlay,
    this.stickyFav = false,
    this.onStickyFav,
  });

  @override
  State<DetailScaffold> createState() => _DetailScaffoldState();
}

class _DetailScaffoldState extends State<DetailScaffold> {
  bool _showSticky = false;

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onScroll);
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    final c = widget.controller;
    if (c == null || !c.hasClients) return;
    final heroH = PosterFlight.headerHeight(MediaQuery.sizeOf(context));
    final show = c.offset > heroH - 140;
    if (show != _showSticky) setState(() => _showSticky = show);
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    void back() => Navigator.of(context).maybePop();
    final hasSticky = widget.controller != null && widget.stickyTitle != null;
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
              Positioned.fill(child: widget.body),
              if (hasSticky)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: ExcludeSemantics(
                    excluding: !_showSticky,
                    child: ExcludeFocus(
                      excluding: !_showSticky,
                      child: IgnorePointer(
                        ignoring: !_showSticky,
                        child: AnimatedSlide(
                          offset: _showSticky ? Offset.zero : const Offset(0, -1),
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          child: AnimatedOpacity(
                            opacity: _showSticky ? 1 : 0,
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            child: Container(
                              decoration: BoxDecoration(
                                color: kBg.withValues(alpha: 0.94),
                                border: Border(
                                    bottom: BorderSide(color: kFg.withValues(alpha: 0.10))),
                              ),
                              child: SafeArea(
                                bottom: false,
                                child: Padding(
                                  // Start padding clears the pinned back button.
                                  padding: const EdgeInsetsDirectional.fromSTEB(76, 8, 20, 8),
                                  child: Row(children: [
                                    if (widget.stickyLogo != null)
                                      ConstrainedBox(
                                        constraints:
                                            const BoxConstraints(maxHeight: 34, maxWidth: 150),
                                        child: NetImage(widget.stickyLogo,
                                            fit: BoxFit.contain, decodeWidth: 300),
                                      )
                                    else
                                      Flexible(
                                        child: BidiText(widget.stickyTitle!,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                                fontSize: 17, fontWeight: FontWeight.w700)),
                                      ),
                                    const Spacer(),
                                    if (widget.onStickyFav != null)
                                      Tooltip(
                                        message: widget.stickyFav ? s.removeFav : s.addFav,
                                        child: IconButton(
                                          icon: Icon(
                                              widget.stickyFav
                                                  ? Icons.check_rounded
                                                  : Icons.add_rounded,
                                              color: widget.stickyFav ? kAccent : kText),
                                          onPressed: widget.onStickyFav,
                                        ),
                                      ),
                                    if (widget.onStickyPlay != null) ...[
                                      const SizedBox(width: 8),
                                      FilledButton.icon(
                                        style: FilledButton.styleFrom(
                                            backgroundColor: kText, foregroundColor: kBg),
                                        onPressed: widget.onStickyPlay,
                                        icon: Icon(macIcon(Icons.play_arrow_rounded), size: 20),
                                        label: Text(widget.stickyPlayLabel ?? s.play,
                                            style: const TextStyle(fontWeight: FontWeight.w700)),
                                      ),
                                    ],
                                  ]),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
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
