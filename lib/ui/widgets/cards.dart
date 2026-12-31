import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import 'smooth_scroll.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import 'cached_image.dart';
import 'item_menu.dart';
import 'ui_kit.dart';
import '../../core/bidi.dart';
import 'mac_icons.dart';
import 'poster_flight.dart';
import '../launcher.dart' show resumeEntry;

/// Hover-scale wrapper for desktop pointer UX.
class Hoverable extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final BorderRadius radius;
  Hoverable({super.key, required this.child, required this.onTap, required this.radius});

  @override
  State<Hoverable> createState() => _HoverableState();
}

const _sheen = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  stops: [0, 0.45],
  colors: [Color(0x24FFFFFF), Color(0x00FFFFFF)],
);

class _HoverableState extends State<Hoverable> {
  final _focus = FocusNode();
  bool _hover = false;
  bool _focused = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      // Cards sliding under a still cursor while scrolling don't animate.
      onEnter: (_) {
        if (!isScrolling(context)) setState(() => _hover = true);
      },
      onExit: (_) {
        if (_hover) setState(() => _hover = false);
      },
      child: InkWell(
        // No ink: avoids repainting the page layer on every hover.
        splashFactory: NoSplash.splashFactory,
        hoverColor: Colors.transparent,
        highlightColor: Colors.transparent,
        focusColor: Colors.transparent,
        borderRadius: widget.radius,
        focusNode: _focus,
        onFocusChange: (focused) => setState(() => _focused = focused),
        onTap: () {
          _focus.requestFocus();
          widget.onTap();
        },
        child: AnimatedScale(
          scale: (_hover || _focused) && !MediaQuery.disableAnimationsOf(context) ? 1.05 : 1,
          duration: Motion.fast,
          curve: Motion.standard,
          child: AnimatedContainer(
            duration: Motion.fast,
            decoration: BoxDecoration(
              borderRadius: widget.radius,
              boxShadow: _hover || _focused ? Elevation.glow(kAccent) : const [],
            ),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              // Hairline keeps posters crisp on dark; keyboard focus gets a
              // clear accent ring.
              decoration: BoxDecoration(
                borderRadius: widget.radius,
                // Apple TV-style sheen across the top-left of a lifted card.
                gradient: _hover || _focused ? _sheen : null,
                border: _focused
                    ? Border.all(color: kAccent, width: 2.5)
                    : Border.all(color: kFg.withValues(alpha: _hover ? 0.22 : 0.06)),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}


/// Netflix-style hover reveal: after a short dwell (or keyboard focus) an
/// action strip fades in over the art. Local state only — the shelf/grid
/// around the card never rebuilds, and the art child is built once.
class _HoverReveal extends StatefulWidget {
  final Widget child;
  final Widget Function(BuildContext context, bool visible) overlay;
  final VoidCallback? onReveal;
  const _HoverReveal({required this.child, required this.overlay, this.onReveal});

  @override
  State<_HoverReveal> createState() => _HoverRevealState();
}

class _HoverRevealState extends State<_HoverReveal> {
  final _visible = ValueNotifier<bool>(false);
  Timer? _dwell;
  bool _hovering = false;
  bool _focusWithin = false;

  @override
  void dispose() {
    _dwell?.cancel();
    _visible.dispose();
    super.dispose();
  }

  void _show() {
    if (_visible.value) return;
    _visible.value = true;
    widget.onReveal?.call();
  }

  void _sync() {
    if (!_hovering && !_focusWithin) {
      _dwell?.cancel();
      _visible.value = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) {
        // Cards sliding under a still cursor while scrolling don't reveal.
        if (isScrolling(context)) return;
        _hovering = true;
        _dwell?.cancel();
        _dwell = Timer(const Duration(milliseconds: 500), () {
          if (mounted && _hovering && !isScrolling(context)) _show();
        });
      },
      onExit: (_) {
        _hovering = false;
        _sync();
      },
      child: Focus(
        canRequestFocus: false,
        onFocusChange: (focused) {
          _focusWithin = focused;
          if (focused) {
            _show(); // keyboard focus reveals immediately, like hover
          } else {
            _sync();
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            ValueListenableBuilder<bool>(
              valueListenable: _visible,
              builder: (context, visible, _) => IgnorePointer(
                ignoring: !visible,
                child: ExcludeSemantics(
                  excluding: !visible,
                  child: ExcludeFocus(
                    excluding: !visible,
                    child: AnimatedOpacity(
                      opacity: visible ? 1 : 0,
                      duration: MediaQuery.disableAnimationsOf(context)
                          ? Duration.zero
                          : const Duration(milliseconds: 180),
                      child: widget.overlay(context, visible),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Round icon button used in hover strips over artwork.
class _RoundAction extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool filled;
  const _RoundAction({required this.icon, required this.tooltip, required this.onPressed, this.filled = false});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: filled ? kAccent : const Color(0xB31A1D24),
        shape: CircleBorder(
          side: filled ? BorderSide.none : BorderSide(color: Colors.white.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(macIcon(icon), size: 19, color: filled ? kOnAccent : kOnMedia),
          ),
        ),
      ),
    );
  }
}

class PosterCard extends StatefulWidget {
  final MediaItem item;
  final VoidCallback onTap;
  final double? progress;
  final String? badge;

  /// Watched check badge (movies). Callers with a precomputed set pass it
  /// in; null falls back to AppState's cached watched-id set. Either way
  /// it's a set lookup — never a per-card query.
  final bool? watched;

  /// Logical-pixel decode width for the poster; NetImage scales it by the
  /// device pixel ratio. Cards display at ~160-180pt, so the default covers
  /// the usual slots without decoding a 2x bitmap. Pass a larger value only
  /// where a card is genuinely displayed wider than this.
  final double decodeWidth;

  /// The item belongs to another saved playlist, so its id means nothing
  /// in the active one: no My List button or genre/watched lookups, and
  /// Play goes through [onTap] (which switches playlists first).
  final bool otherPlaylist;
  PosterCard(
      {super.key,
      required this.item,
      required this.onTap,
      this.progress,
      this.badge,
      this.watched,
      this.decodeWidth = 170,
      this.otherPlaylist = false});

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  final _posterKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    AppState.instance.progressTick.addListener(_onProgressTick);
  }

  @override
  void dispose() {
    AppState.instance.progressTick.removeListener(_onProgressTick);
    super.dispose();
  }

  /// My List may have been toggled elsewhere (menu, details, hero):
  /// refresh the cached hover state instead of showing the old check.
  void _onProgressTick() {
    if (_inMyList == null || widget.otherPlaylist || !mounted) return;
    final on = isInMyList(item);
    if (on != _inMyList) setState(() => _inMyList = on);
  }

  @override
  void didUpdateWidget(PosterCard old) {
    super.didUpdateWidget(old);
    // A reused slot now showing another title must not keep the previous
    // title's cached genre / My List state.
    if (old.item.kind != widget.item.kind ||
        old.item.id != widget.item.id ||
        old.item.genre != widget.item.genre ||
        old.otherPlaylist != widget.otherPlaylist) {
      _inMyList = null;
      _genre = null;
    }
  }

  /// Opens the item, noting where this poster is so the details page can
  /// grow out of it.
  void _open() {
    PosterFlight.record(_posterKey.currentContext, item, this);
    widget.onTap();
  }

  // Loaded lazily on first hover/focus reveal (never in build): grid rows
  // carry narrow columns, so genre and My List state come from one lookup.
  bool? _inMyList;
  String? _genre;

  MediaItem get item => widget.item;

  void _loadHoverData() {
    if (_inMyList != null) return;
    final app = AppState.instance;
    if (widget.otherPlaylist) {
      _inMyList = false;
      _genre = item.genre;
    } else {
      _inMyList = isInMyList(item);
      _genre = item.genre ?? app.catalog.item(item.kind, item.id)?.genre;
    }
    if (mounted) setState(() {});
    _prefetchDetails(app);
  }

  /// Hover/focus dwell means a click is likely: warm the details caches
  /// (provider info + TMDB) so the page opens already populated. Both
  /// are cache-first, so a repeat hover costs nothing, and failures are
  /// swallowed — the details page retries for real.
  void _prefetchDetails(AppState app) {
    if (widget.otherPlaylist || item.kind == MediaKind.live) return;
    final isMovie = item.kind == MediaKind.movie;
    unawaited(app.catalog
        .details(isMovie ? 'vod:${item.id}' : 'series:${item.id}',
            () => isMovie ? app.api.vodInfo(item.id) : app.api.seriesInfo(item.id))
        .then((_) {}, onError: (_) {}));
    unawaited(app.tmdb
        .fetch(
          type: isMovie ? 'movie' : 'tv',
          cacheKey: '${isMovie ? 'movie' : 'series'}:${item.id}',
          tmdbId: item.tmdb,
          title: item.name,
          year: item.year,
          language: app.locale.languageCode,
        )
        .then((_) {}, onError: (_) {}));
  }

  Widget _overlay(BuildContext context, bool visible) {
    final s = S.of(context);
    final meta = [
      if (_genre != null && _genre!.trim().isNotEmpty) _genre!.split(',').first.trim(),
      if (item.year != null) item.year!,
      if (item.hasRating) '★ ${item.rating.toStringAsFixed(1)}',
    ].join(' · ');
    return Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: double.infinity,
        child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Color(0xE6000000)],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 22, 8, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                _RoundAction(
                  icon: Icons.play_arrow_rounded,
                  tooltip: s.play,
                  filled: true,
                  onPressed: widget.otherPlaylist ? widget.onTap : () => playPosterItem(context, item),
                ),
                if (!widget.otherPlaylist) ...[
                  const SizedBox(width: 6),
                  _RoundAction(
                    icon: (_inMyList ?? false) ? Icons.check_rounded : Icons.add_rounded,
                    tooltip: (_inMyList ?? false)
                        ? (s.ar ? 'شيل من قائمتي' : 'Remove from My List')
                        : (s.ar ? 'أضف لقائمتي' : 'Add to My List'),
                    onPressed: () => setState(() => _inMyList = togglePosterMyList(item)),
                  ),
                ],
                const Spacer(),
                _RoundAction(
                  icon: Icons.info_outline_rounded,
                  tooltip: s.moreInfo,
                  onPressed: _open,
                ),
              ]),
              if (meta.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: kOnMedia, fontSize: 11.5, fontWeight: FontWeight.w600)),
              ],
            ],
          ),
        ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(12);
    final meta = [
      if (item.year != null) item.year!,
      if (item.hasRating) '★ ${item.rating.toStringAsFixed(1)}',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: GestureDetector(
            onSecondaryTapUp: widget.otherPlaylist ? null : (d) => showItemMenu(context, d.globalPosition, item),
            onLongPressStart: widget.otherPlaylist ? null : (d) => showItemMenu(context, d.globalPosition, item),
            child: Hoverable(
            onTap: _open,
            radius: radius,
            child: ValueListenableBuilder<Object?>(
              valueListenable: PosterFlight.flying,
              // Hidden while its copy flies to or from the details page.
              builder: (context, owner, child) => Opacity(opacity: owner == this ? 0 : 1, child: child),
              child: ClipRRect(
              key: _posterKey,
              borderRadius: radius,
              child: _HoverReveal(
                onReveal: _loadHoverData,
                overlay: _overlay,
                child: Stack(
                fit: StackFit.expand,
                children: [
                  NetImage(item.image,
                      key: ValueKey('poster:${item.kind.key}:${item.id}:${item.image}'),
                      decodeWidth: widget.decodeWidth,
                      fallbackText: item.title,
                      fallback: TmdbPosterFallback(item: item, decodeWidth: widget.decodeWidth)),
                  const Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x33000000), Colors.transparent, Color(0x66000000)],
                            stops: [0, 0.42, 1],
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (item.kind == MediaKind.movie &&
                      (widget.watched ?? (!widget.otherPlaylist && AppState.instance.watchedMovieIds.contains(item.id))))
                    PositionedDirectional(
                      top: 8,
                      end: 8,
                      child: Tooltip(
                        message: S.of(context).ar ? 'تمت المشاهدة' : 'Watched',
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: kAccent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(Icons.check_rounded, size: 18, color: kOnAccent),
                        ),
                      ),
                    ),
                  if (item.quality >= 3)
                    PositionedDirectional(
                      top: item.kind == MediaKind.movie &&
                              (widget.watched ??
                                  (!widget.otherPlaylist && AppState.instance.watchedMovieIds.contains(item.id)))
                          ? 48
                          : 8,
                      end: 8,
                      child: _Badge(text: qualityLabel(item.quality), color: kOnMedia),
                    ),
                  PositionedDirectional(
                    top: 8,
                    start: 8,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.badge != null) _Badge(text: widget.badge!, color: kOnMedia),
                        if (widget.badge != null) const SizedBox(height: 6),
                        if (item.hasRating)
                          _Badge(text: item.rating.toStringAsFixed(1), icon: Icons.star_rounded),
                      ],
                    ),
                  ),
                  if (widget.progress != null && widget.progress! > 0)
                    Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(widget.progress!)),
                ],
                ),
              ),
            ),
            ),
          ),
          ),
        ),
        SizedBox(height: 8),
        BidiText(item.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
        if (meta.isNotEmpty)
          Text(meta, style: TextStyle(color: kMuted, fontSize: 12)),
      ],
    );
  }
}

class ChannelCard extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  final bool favorite;
  final VoidCallback? onFavorite;
  final VoidCallback? onGuide;

  /// The same channel in other qualities (best first, includes [item]).
  final List<MediaItem> variants;
  final ValueChanged<MediaItem>? onPlayVariant;
  ChannelCard({
    super.key,
    required this.item,
    required this.onTap,
    this.favorite = false,
    this.onFavorite,
    this.onGuide,
    this.variants = const [],
    this.onPlayVariant,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(14);
    // What's on now (cached EPG only; never fetches).
    final t = DateTime.now();
    final now = AppState.instance.epgOrNull
        ?.forChannel(item.id, t, t.add(const Duration(minutes: 1)))
        .where((p) => p.isLiveAt(t))
        .firstOrNull;
    final fraction = now == null
        ? null
        : t.difference(now.start).inSeconds / (now.end.difference(now.start).inSeconds).clamp(1, 1 << 30);
    final qualities = variants.length > 1 ? {for (final v in variants) qualityLabel(v.quality)}.join(' · ') : null;
    void pickQuality(Offset at) {
      if (variants.length < 2 || onPlayVariant == null) return;
      unawaited(showQualityMenu(context, at, variants).then((v) {
        if (v != null) onPlayVariant!(v);
      }));
    }

    return GestureDetector(
      onSecondaryTapUp: (d) => pickQuality(d.globalPosition),
      onLongPressStart: (d) => pickQuality(d.globalPosition),
      child: Hoverable(
      onTap: onTap,
      radius: radius,
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: kSurface2,
          borderRadius: radius,
          border: Border.all(color: kStroke),
        ),
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              child: Column(
                children: [
                  Expanded(
                    child: NetImage(item.image,
                        fit: BoxFit.contain, decodeWidth: 200, fallbackText: item.title),
                  ),
                  const SizedBox(height: 8),
                  Tooltip(
                    message: item.title,
                    child: BidiText(item.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  ),
                  if (now != null) ...[
                    const SizedBox(height: 2),
                    BidiText(now.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 11.5, color: kMuted)),
                  ],
                ],
              ),
            ),
            if (onGuide != null)
              PositionedDirectional(
                top: 2,
                start: 2,
                child: IconButton(
                  tooltip: S.of(context).ar ? 'دليل برامج القناة' : 'Channel programme guide',
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  onPressed: onGuide,
                  icon: Icon(Icons.view_timeline_outlined, color: kText.withValues(alpha: 0.8)),
                ),
              ),
            if (onFavorite != null)
              PositionedDirectional(
                top: 2,
                end: 2,
                child: IconButton(
                  tooltip: favorite
                      ? (S.of(context).ar ? 'شيل من المفضلة' : 'Remove from favourites')
                      : (S.of(context).ar ? 'أضف للمفضلة' : 'Add to favourites'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  onPressed: onFavorite,
                  icon: Icon(favorite ? Icons.star_rounded : Icons.star_outline_rounded,
                      color: favorite ? kAccent : kMuted),
                ),
              ),
            if (fraction != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SizedBox(
                  height: 3,
                  child: FractionallySizedBox(
                    alignment: AlignmentDirectional.centerStart,
                    widthFactor: fraction.clamp(0.0, 1.0),
                    child: ColoredBox(color: kAccent),
                  ),
                ),
              ),
            if (qualities != null)
              Positioned(
                top: 10,
                left: 0,
                right: 0,
                child: Center(
                  child: Tooltip(
                    message: S.of(context).ar ? 'كليك يمين لاختيار الجودة' : 'Right-click to pick a quality',
                    child: _Badge(text: qualities, color: kOnMedia),
                  ),
                ),
              ),
          ],
        ),
      ),
      ),
    );
  }
}

/// Menu of a channel's quality variants (best first); returns the pick.
Future<MediaItem?> showQualityMenu(BuildContext context, Offset at, List<MediaItem> variants) {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  return showMenu<MediaItem>(
    context: context,
    position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
    items: [
      PopupMenuItem<MediaItem>(
        enabled: false,
        child: Text(S.of(context).ar ? 'الجودة' : 'Quality', style: TypeScale.label.copyWith(color: kMuted)),
      ),
      for (final v in variants)
        PopupMenuItem<MediaItem>(
          value: v,
          child: Row(children: [
            SizedBox(
              width: 44,
              child: Text(qualityLabel(v.quality), style: TypeScale.label.copyWith(color: kAccent)),
            ),
            Flexible(child: Text(v.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
        ),
    ],
  );
}

/// Landscape card used in the "Continue watching" row.
class ContinueCard extends StatefulWidget {
  final ProgressEntry entry;
  final VoidCallback onTap;
  ContinueCard({super.key, required this.entry, required this.onTap});

  @override
  State<ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<ContinueCard> {
  String? _backdrop;

  ProgressEntry get entry => widget.entry;

  @override
  void initState() {
    super.initState();
    _backdrop = _resolveBackdrop();
  }

  @override
  void didUpdateWidget(ContinueCard old) {
    super.didUpdateWidget(old);
    // A reused slot now showing another entry must not keep the previous
    // entry's backdrop.
    if (old.entry.key != widget.entry.key ||
        old.entry.kind != widget.entry.kind ||
        old.entry.itemId != widget.entry.itemId ||
        old.entry.seriesId != widget.entry.seriesId ||
        old.entry.image != widget.entry.image) {
      _backdrop = _resolveBackdrop();
    }
  }

  /// Prefer backdrop art over the stored (often poster/episode) image.
  /// One indexed lookup per card, outside build; decode width unchanged.
  String? _resolveBackdrop() {
    try {
      final app = AppState.instance;
      final item = entry.kind == 'movie'
          ? app.catalog.item(MediaKind.movie, entry.itemId)
          : entry.seriesId == null
              ? null
              : app.catalog.item(MediaKind.series, entry.seriesId!);
      final backdrop = item?.backdrop;
      if (backdrop != null && backdrop.isNotEmpty && backdrop != entry.image) {
        return backdrop;
      }
    } catch (_) {
      // Art preference only; stored image still shows.
    }
    return null;
  }

  /// The row stands for the whole series, so its X takes the series off;
  /// the menu also offers this episode alone.
  void _remove({bool episodeOnly = false}) {
    final app = AppState.instance;
    final sid = entry.seriesId;
    if (sid != null && !episodeOnly) {
      app.progress.hideSeries(sid);
    } else {
      app.progress.hide(entry.key);
    }
    app.bumpProgress();
  }

  void _markWatched() {
    final app = AppState.instance;
    app.progress.setWatched(entry.key, true);
    app.bumpProgress();
  }

  Future<void> _menu(Offset at) async {
    final s = S.of(context);
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    PopupMenuItem<String> entryItem(String v, IconData icon, String label) => PopupMenuItem(
          value: v,
          child: Row(children: [Icon(macIcon(icon), size: 20, color: kMuted), const SizedBox(width: 12), Text(label)]),
        );
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        entryItem('details', Icons.info_outline_rounded, s.moreInfo),
        entryItem('restart', Icons.replay_rounded, s.startOver),
        entryItem('watched', Icons.done_rounded, s.ar ? 'علّمه متشاف' : 'Mark as watched'),
        entryItem('remove', Icons.close_rounded,
            entry.seriesId != null
                ? (s.ar ? 'شيل المسلسل من متابعة المشاهدة' : 'Remove series from Continue Watching')
                : (s.ar ? 'شيل من متابعة المشاهدة' : 'Remove from Continue Watching')),
        if (entry.seriesId != null)
          entryItem('remove_episode', Icons.remove_circle_outline_rounded,
              s.ar ? 'شيل الحلقة دي بس' : 'Remove this episode only'),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'details':
        openContinueDetails(context, entry);
      case 'restart':
        unawaited(resumeEntry(context, entry, fromStart: true));
      case 'watched':
        _markWatched();
      case 'remove':
        _remove();
      case 'remove_episode':
        _remove(episodeOnly: true);
    }
  }

  Widget _overlay(BuildContext context, bool visible) {
    final s = S.of(context);
    return Align(
      alignment: AlignmentDirectional.topEnd,
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _RoundAction(
            icon: Icons.info_outline_rounded,
            tooltip: s.moreInfo,
            onPressed: () => openContinueDetails(context, entry),
          ),
          const SizedBox(width: 6),
          _RoundAction(
            icon: Icons.done_rounded,
            tooltip: s.ar ? 'علّمه متشاف' : 'Mark as watched',
            onPressed: _markWatched,
          ),
          const SizedBox(width: 6),
          _RoundAction(
            icon: Icons.close_rounded,
            tooltip: entry.seriesId != null
                ? (s.ar ? 'شيل المسلسل من متابعة المشاهدة' : 'Remove series from Continue Watching')
                : (s.ar ? 'شيل من متابعة المشاهدة' : 'Remove from Continue Watching'),
            onPressed: () => _remove(),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final radius = BorderRadius.circular(12);
    // subtitle usually stores "S1:E2"; only show it when it carries an
    // actual episode name beyond the S/E pair already displayed.
    final epName = entry.subtitle != null &&
            !RegExp(r'^S\d+:E\d+$').hasMatch(entry.subtitle!.trim())
        ? entry.subtitle!.trim()
        : null;
    final sub = [
      if (entry.season != null && entry.episode != null) s.se(entry.season!, entry.episode!),
      if (epName != null && epName.isNotEmpty) epName,
      if (entry.queued) s.nextEpisode else if (entry.durationMs > 0) s.minutesLeft(entry.minutesLeft),
    ].join(' · ');
    final action = entry.queued ? s.nextEpisode : s.resume;
    return SizedBox(
      width: 290,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: GestureDetector(
              onSecondaryTapUp: (d) => unawaited(_menu(d.globalPosition)),
              onLongPressStart: (d) => unawaited(_menu(d.globalPosition)),
              child: Hoverable(
              onTap: widget.onTap,
              radius: radius,
              child: ClipRRect(
                borderRadius: radius,
                child: _HoverReveal(
                  overlay: _overlay,
                  child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetImage(_backdrop ?? entry.image,
                        key: ValueKey('continue:${entry.key}:${_backdrop ?? entry.image}'),
                        decodeWidth: 300,
                        fallbackText: entry.title),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xCC000000)],
                          stops: [0.5, 1],
                        ),
                      ),
                    ),
                    PositionedDirectional(
                      start: 10,
                      bottom: 10,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xDD17171A),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(Icons.play_arrow_rounded, color: kOnMedia, size: 20),
                            const SizedBox(width: 4),
                            Text(action, style: TextStyle(color: kOnMedia, fontWeight: FontWeight.w700)),
                          ]),
                        ),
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
            ),
          ),
          SizedBox(height: 8),
          BidiText(entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          Text(sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: kMuted, fontSize: 12.5)),
        ],
      ),
    );
  }
}

class ProgressBar extends StatelessWidget {
  final double value;
  ProgressBar(this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 4,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: Color(0x66FFFFFF)),
          FractionallySizedBox(
            alignment: AlignmentDirectional.centerStart,
            widthFactor: value.clamp(0.0, 1.0),
            child: ColoredBox(color: kAccent),
          ),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;
  final Color? color;
  final IconData? icon;
  const _Badge({required this.text, this.color, this.icon});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: kScrim,
        borderRadius: BorderRadius.circular(Radii.s),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(macIcon(icon!), size: 13, color: kAccent), const SizedBox(width: 2)],
        Text(text, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color ?? kOnMedia)),
      ]),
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

  ShelfRow({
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
  // A notifier (not setState) so hovering a row never rebuilds its posters.
  final _hover = ValueNotifier<bool>(false);

  @override
  void dispose() {
    _ctrl.dispose();
    _hover.dispose();
    super.dispose();
  }

  void _page(int dir) {
    if (!_ctrl.hasClients) return;
    final pos = _ctrl.position;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // In RTL the list's scroll axis is reversed visually.
    final delta = pos.viewportDimension * 0.85 * dir * (rtl ? -1 : 1);
    final target = (pos.pixels + delta).clamp(pos.minScrollExtent, pos.maxScrollExtent);
    _ctrl.animateTo(target, duration: Duration(milliseconds: 450), curve: Curves.easeOutCubic);
  }

  Widget _arrow(IconData icon, int dir, {required bool left}) {
    final ar = S.of(context).ar;
    // Physical direction, matching the chevron: in RTL the left arrow
    // still pages towards the (visually) previous shelf items.
    final label = left
        ? (ar ? 'العناصر اللي قبل كده' : 'Scroll shelf left')
        : (ar ? 'العناصر اللي بعد كده' : 'Scroll shelf right');
    return Positioned(
      left: left ? 0 : null,
      right: left ? null : 0,
      top: 0,
      bottom: 30,
      // Semantics live outside the IgnorePointer below: the arrow is
      // invisible until hover/focus, but a screen reader must still be
      // able to find and activate it.
      child: Semantics(
        button: true,
        label: label,
        onTap: () => _page(dir),
        child: ValueListenableBuilder<bool>(
          valueListenable: _hover,
          builder: (context, hover, child) => AnimatedOpacity(
            opacity: hover ? 1 : 0,
            duration: const Duration(milliseconds: 180),
            child: IgnorePointer(ignoring: !hover, child: child),
          ),
          child: Tooltip(
            message: label,
            // The Semantics node above is the one announced; the InkWell
            // is the pointer/keyboard target only.
            child: ExcludeSemantics(
              child: Material(
                color: const Color(0x99000000),
                child: InkWell(
                  // No ink: avoids repainting the page layer on every hover.
                  splashFactory: NoSplash.splashFactory,
                  hoverColor: Colors.transparent,
                  highlightColor: Colors.transparent,
                  focusColor: Colors.transparent,
                  // Keyboard focus reveals the arrow like hover does, so
                  // it is never an invisible tab stop.
                  onFocusChange: (focused) => _hover.value = focused,
                  onTap: () => _page(dir),
                  child: SizedBox(width: 44, child: Icon(icon, size: 34, color: kOnMedia)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }


  @override
  Widget build(BuildContext context) {
    if (widget.count == 0) return const SizedBox.shrink();
    final compact = MediaQuery.sizeOf(context).width < 600;
    final sidePadding = compact ? 18.0 : 32.0;
    return Padding(
      padding: EdgeInsets.only(top: compact ? 20 : 26),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: sidePadding),
            child: SectionHeader(title: widget.title, compact: compact),
          ),
          const SizedBox(height: Space.m),
          MouseRegion(
            onEnter: (_) => _hover.value = true,
            onExit: (_) => _hover.value = false,
            child: SizedBox(
              height: widget.height,
              child: Stack(
                children: [
                  ListView.separated(
                    key: const PageStorageKey<String>('shelf-scroll'),
                    controller: _ctrl,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.symmetric(horizontal: sidePadding, vertical: 6),
                    itemCount: widget.count,
                    separatorBuilder: (_, __) => SizedBox(width: compact ? 10 : 16),
                    itemBuilder: (c, i) {
                      final child = widget.builder(c, i);
                      // Carry the child's identity key onto the slot so a
                      // reordered shelf moves card state with its title.
                      return SizedBox(key: child.key, width: widget.itemWidth, child: child);
                    },
                  ),
                  // Physical left / right arrows regardless of text direction.
                  if (!compact) _arrow(Icons.chevron_left_rounded, -1, left: true),
                  if (!compact) _arrow(Icons.chevron_right_rounded, 1, left: false),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Netflix-style "Top 10" tile: big outlined rank number behind the poster.
class Top10Card extends StatefulWidget {
  final int rank;
  final MediaItem item;
  final VoidCallback onTap;
  Top10Card({super.key, required this.rank, required this.item, required this.onTap});

  @override
  State<Top10Card> createState() => _Top10CardState();
}

class _Top10CardState extends State<Top10Card> {
  final _posterKey = GlobalKey();

  int get rank => widget.rank;
  MediaItem get item => widget.item;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(10);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        PositionedDirectional(
          start: 0,
          bottom: -18,
          child: Text(
            '$rank',
            style: TextStyle(
              fontSize: 170,
              height: 1,
              fontWeight: FontWeight.w700,
              letterSpacing: -12,
              foreground: Paint()
                ..style = PaintingStyle.stroke
                ..strokeWidth = 4
                ..color = const Color(0xFF6B7186),
            ),
          ),
        ),
        PositionedDirectional(
          end: 0,
          top: 6,
          bottom: 6,
          width: 145,
          child: Hoverable(
            onTap: () {
              PosterFlight.recordSource(_posterKey, item);
              widget.onTap();
            },
            radius: radius,
            child: PosterFlightSource(
              key: _posterKey,
              child: ClipRRect(
                borderRadius: radius,
                child: NetImage(item.image, decodeWidth: 160, fallbackText: item.title),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// "Live now" tile: channel logo, name, the current programme and how far
/// into it we are.
class LiveNowCard extends StatelessWidget {
  final MediaItem item;
  final VoidCallback onTap;
  const LiveNowCard({super.key, required this.item, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final now = DateTime.now();
    final programmes = AppState.instance.epg.forChannel(item.id, now, now.add(const Duration(minutes: 1)));
    final current = programmes.where((p) => p.isLiveAt(now)).firstOrNull;
    final fraction = current == null
        ? null
        : now.difference(current.start).inSeconds / current.end.difference(current.start).inSeconds.clamp(1, 1 << 30);
    final radius = BorderRadius.circular(Radii.l);
    return Hoverable(
      onTap: onTap,
      radius: radius,
      child: Container(
        decoration: BoxDecoration(
          borderRadius: radius,
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [kSurface2, kSurface],
          ),
          border: Border.all(color: kStroke),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(children: [
          Padding(
            padding: const EdgeInsets.all(Space.m),
            child: Row(children: [
              Container(
                width: 72,
                height: 72,
                padding: const EdgeInsets.all(Space.s),
                decoration: BoxDecoration(
                  color: kInk,
                  borderRadius: BorderRadius.circular(Radii.m),
                  border: Border.all(color: kStroke),
                ),
                child: NetImage(item.image, fit: BoxFit.contain, decodeWidth: 72, fallbackText: item.title),
              ),
              const SizedBox(width: Space.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(children: [
                      LiveBadge(label: s.ar ? 'مباشر' : 'LIVE'),
                      const SizedBox(width: Space.s),
                      Expanded(
                        child: BidiText(item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TypeScale.label.copyWith(color: kText)),
                      ),
                    ]),
                    const SizedBox(height: 6),
                    BidiText(current?.title ?? (s.ar ? 'مفيش دليل برامج' : 'No guide data'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TypeScale.caption.copyWith(color: current == null ? kMuted : kText.withValues(alpha: 0.8), fontSize: 12.5)),
                  ],
                ),
              ),
            ]),
          ),
          if (fraction != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: SizedBox(
                height: 3,
                child: FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: fraction.clamp(0.0, 1.0),
                  child: ColoredBox(color: kAccent),
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Shown when a playlist poster is missing or fails to load: the TMDB
/// poster for the title when a TMDB key is set, else the plain "no
/// artwork" card. Lookups are cached for a week, misses included.
class TmdbPosterFallback extends StatefulWidget {
  final MediaItem item;
  final double decodeWidth;
  const TmdbPosterFallback({super.key, required this.item, required this.decodeWidth});

  @override
  State<TmdbPosterFallback> createState() => _TmdbPosterFallbackState();
}

class _TmdbPosterFallbackState extends State<TmdbPosterFallback> {
  // One lookup per title per run, shared across cards and rebuilds.
  static final Map<String, Future<String?>> _lookups = {};
  Future<String?>? _poster;

  @override
  void initState() {
    super.initState();
    _poster = _resolve();
  }

  @override
  void didUpdateWidget(TmdbPosterFallback old) {
    super.didUpdateWidget(old);
    if (old.item.kind != widget.item.kind ||
        old.item.id != widget.item.id ||
        old.item.tmdb != widget.item.tmdb ||
        old.item.title != widget.item.title ||
        old.item.year != widget.item.year) {
      _poster = _resolve();
    }
  }

  Future<String?>? _resolve() {
    final app = AppState.instance;
    final it = widget.item;
    if (it.kind == MediaKind.live || !app.tmdb.enabled) return null;
    final key = '${it.kind.key}:${it.id}:${app.locale.languageCode}';
    return _lookups[key] ??= app.tmdb
        .fetch(
          type: it.kind == MediaKind.series ? 'tv' : 'movie',
          // Own cache key: a miss here must not hide art on the details page.
          cacheKey: 'poster:${it.kind.key}:${it.id}',
          tmdbId: it.tmdb,
          title: it.title,
          year: it.year,
          language: app.locale.languageCode,
        )
        .then((info) => info?.poster);
  }

  @override
  Widget build(BuildContext context) {
    final plain = NetImage(null, fallbackText: widget.item.title);
    final f = _poster;
    if (f == null) return plain;
    return FutureBuilder<String?>(
      future: f,
      builder: (context, snap) {
        final url = snap.data;
        if (url == null) return plain;
        return NetImage(url, decodeWidth: widget.decodeWidth, fallbackText: widget.item.title);
      },
    );
  }
}
