import 'package:flutter/material.dart';

import '../../core/layout.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/progress_repo.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cards.dart';

/// "My List": what you're currently watching + titles you saved.
class MyListScreen extends StatelessWidget {
  const MyListScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppState.instance;
    return ValueListenableBuilder<int>(
      valueListenable: app.progressTick,
      builder: (context, _, __) => ValueListenableBuilder<int>(
        valueListenable: app.catalogTick,
        builder: (context, _, __) => _body(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    final s = S.of(context);
    final app = AppState.instance;
    final cont = app.progress.continueWatching(limit: 30);
    final watching = <(MediaItem, SeriesProgress)>[
      for (final w in app.progress.watchingSeries(limit: 60))
        if (app.catalog.item(MediaKind.series, w.seriesId) case final m?) (m, w),
    ];
    final favs = app.catalog.favorites().where((m) => m.kind != MediaKind.live).toList();

    SliverGridDelegate posters() => const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 175,
          mainAxisSpacing: 22,
          crossAxisSpacing: 16,
          childAspectRatio: 0.56,
        );

    Widget header(String t) => Padding(
          padding: const EdgeInsets.fromLTRB(32, 30, 32, 14),
          child: Text(t, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
        );

    final empty = cont.isEmpty && watching.isEmpty && favs.isEmpty;

    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: SizedBox(height: TopInset.of(context))),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(32, 12, 32, 0),
          sliver: SliverToBoxAdapter(
            child: Text(s.myList, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900)),
          ),
        ),
        if (empty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.bookmark_add_outlined, size: 56, color: kMuted),
                const SizedBox(height: 14),
                Text(s.myListEmpty, textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
              ]),
            ),
          ),
        if (cont.isNotEmpty) ...[
          SliverToBoxAdapter(child: header(s.continueWatching)),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 300,
                mainAxisSpacing: 18,
                crossAxisSpacing: 16,
                childAspectRatio: 1.25,
              ),
              itemCount: cont.length,
              itemBuilder: (c, i) => ContinueCard(entry: cont[i], onTap: () => resumeEntry(c, cont[i])),
            ),
          ),
        ],
        if (watching.isNotEmpty) ...[
          SliverToBoxAdapter(child: header(s.watchingNow)),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            sliver: SliverGrid.builder(
              gridDelegate: posters(),
              itemCount: watching.length,
              itemBuilder: (c, i) {
                final (m, p) = watching[i];
                return PosterCard(
                  item: m,
                  progress: p.total == null ? null : p.fraction,
                  badge: p.total == null ? '${p.watched}' : '${p.watched}/${p.total}',
                  onTap: () => openItem(c, m),
                );
              },
            ),
          ),
        ],
        if (favs.isNotEmpty) ...[
          SliverToBoxAdapter(child: header(s.favorites)),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            sliver: SliverGrid.builder(
              gridDelegate: posters(),
              itemCount: favs.length,
              itemBuilder: (c, i) => PosterCard(item: favs[i], onTap: () => openItem(c, favs[i])),
            ),
          ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 56)),
      ],
    );
  }
}
