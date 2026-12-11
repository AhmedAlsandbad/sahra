import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import 'mac_icons.dart';

enum _ItemAction { play, details, myList, watched, hideCategory }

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
      if (item.kind == MediaKind.movie) {
        unawaited(playMovie(context, item, app.catalog.cachedDetails('vod:${item.id}')));
      } else {
        openItem(context, app.catalog.item(item.kind, item.id) ?? item);
      }
    case _ItemAction.details:
      openItem(context, app.catalog.item(item.kind, item.id) ?? item);
    case _ItemAction.myList:
      app.toggleMyList(item.kind, item.id);
      app.bumpProgress();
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
