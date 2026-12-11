import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import 'mac_icons.dart';

enum _ItemAction { play, details, myList, watched, hideCategory }

/// Play action shared by the poster menu and hover-card buttons: movies play
/// directly, series open details (an episode needs the series payload).
void playPosterItem(BuildContext context, MediaItem item) {
  final app = AppState.instance;
  if (item.kind == MediaKind.movie) {
    unawaited(playMovie(context, item, app.catalog.cachedDetails('vod:${item.id}')));
  } else {
    openItem(context, app.catalog.item(item.kind, item.id) ?? item);
  }
}

/// Details action shared by the poster menu and hover-card buttons.
void openPosterDetails(BuildContext context, MediaItem item) {
  openItem(context, AppState.instance.catalog.item(item.kind, item.id) ?? item);
}

bool isInMyList(MediaItem item) => AppState.instance.catalog.isFavorite(item.kind, item.id);

/// Toggles My List (with Trakt sync via AppState) and returns the new state.
bool togglePosterMyList(MediaItem item) {
  final app = AppState.instance;
  final on = app.toggleMyList(item.kind, item.id);
  app.bumpProgress();
  return on;
}

/// Details for a Continue-watching entry (movie or its series).
void openContinueDetails(BuildContext context, ProgressEntry entry) {
  final app = AppState.instance;
  if (entry.kind == 'movie') {
    openPosterDetails(
        context,
        app.catalog.item(MediaKind.movie, entry.itemId) ??
            MediaItem(kind: MediaKind.movie, id: entry.itemId, name: entry.title, image: entry.image, ext: entry.ext));
  } else if (entry.seriesId != null) {
    openPosterDetails(
        context,
        app.catalog.item(MediaKind.series, entry.seriesId!) ??
            MediaItem(kind: MediaKind.series, id: entry.seriesId!, name: entry.title, image: entry.image));
  }
}

/// Right-click / long-press menu for a poster: play, details, My List,
/// mark watched (movies) and hide its category.
Future<void> showItemMenu(BuildContext context, Offset at, MediaItem item) async {
  final s = S.of(context);
  final app = AppState.instance;
  final fav = app.catalog.isFavorite(item.kind, item.id);
  final watched = item.kind == MediaKind.movie && (app.progress.get(movieKey(item.id))?.watched ?? false);
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  PopupMenuItem<_ItemAction> entry(_ItemAction a, IconData icon, String label) => PopupMenuItem(
        value: a,
        child: Row(children: [Icon(macIcon(icon), size: 20, color: kMuted), const SizedBox(width: 12), Text(label)]),
      );
  final action = await showMenu<_ItemAction>(
    context: context,
    position: RelativeRect.fromRect(at & const Size(1, 1), Offset.zero & overlay.size),
    items: [
      entry(_ItemAction.play, Icons.play_arrow_rounded, s.play),
      entry(_ItemAction.details, Icons.info_outline_rounded, s.moreInfo),
      entry(_ItemAction.myList, fav ? Icons.remove_circle_outline_rounded : Icons.add_rounded,
          fav ? (s.ar ? 'شيل من قائمتي' : 'Remove from My List') : (s.ar ? 'أضف لقائمتي' : 'Add to My List')),
      if (item.kind == MediaKind.movie)
        entry(_ItemAction.watched, watched ? Icons.remove_done_rounded : Icons.done_rounded,
            watched ? (s.ar ? 'علّمه مش متشاف' : 'Mark as unwatched') : (s.ar ? 'علّمه متشاف' : 'Mark as watched')),
      if (item.categoryId != null)
        entry(_ItemAction.hideCategory, Icons.visibility_off_outlined, s.ar ? 'إخفاء القسم ده' : 'Hide this category'),
    ],
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case _ItemAction.play:
      playPosterItem(context, item);
    case _ItemAction.details:
      openPosterDetails(context, item);
    case _ItemAction.myList:
      togglePosterMyList(item);
    case _ItemAction.watched:
      final key = movieKey(item.id);
      if (app.progress.get(key) != null) {
        app.progress.setWatched(key, !watched);
      } else {
        app.progress.save(ProgressEntry(
          key: key, kind: 'movie', itemId: item.id, title: item.title, image: item.image, ext: item.ext,
          positionMs: 1, durationMs: 1, watched: true, updatedAt: DateTime.now().millisecondsSinceEpoch,
        ));
      }
      app.bumpProgress();
    case _ItemAction.hideCategory:
      app.prefs.setHidden(item.kind.key, item.categoryId!, true);
      app.layoutTick.value++;
  }
}
