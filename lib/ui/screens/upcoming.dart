import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart' show openItem;
import '../widgets/cached_image.dart';

/// Upcoming episodes of the shows you watch or saved, from TMDB's
/// "next episode to air". Needs TMDB (built in or your own key).
Future<List<(MediaItem, NextAir)>> loadUpcoming(AppState app, {Duration ahead = const Duration(days: 60)}) async {
  if (!app.tmdb.enabled) return const [];
  final ids = <int>{...app.progress.followedSeriesIds(), ...app.catalog.favoriteIds(MediaKind.series)};
  final shows = [
    for (final id in ids.take(60))
      if (app.catalog.item(MediaKind.series, id) case final m?) m,
  ];
  final lang = app.locale.languageCode;
  final today = DateTime.now();
  final from = DateTime(today.year, today.month, today.day);
  final until = from.add(ahead);
  final out = <(MediaItem, NextAir)>[];
  // A few at a time: TMDB allows plenty, but the first load shouldn't burst.
  for (var i = 0; i < shows.length; i += 4) {
    final batch = shows.skip(i).take(4).toList();
    final got = await Future.wait([
      for (final m in batch)
        app.tmdb.nextEpisode(seriesId: m.id, tmdbId: m.tmdb, title: m.name, year: m.year, language: lang),
    ]);
    for (var j = 0; j < batch.length; j++) {
      final n = got[j];
      if (n != null && !n.date.isBefore(from) && n.date.isBefore(until)) out.add((batch[j], n));
    }
  }
  out.sort((a, b) => a.$2.date.compareTo(b.$2.date));
  return out;
}

/// "Jan 5" / "5 يناير", plus S/E.
String upcomingBadge(NextAir n, MaterialLocalizations loc) {
  final day = loc.formatShortMonthDay(n.date);
  final se = n.season != null && n.episode != null ? ' · S${n.season}E${n.episode}' : '';
  return '$day$se';
}

class UpcomingScreen extends StatefulWidget {
  const UpcomingScreen({super.key});

  @override
  State<UpcomingScreen> createState() => _UpcomingScreenState();
}

class _UpcomingScreenState extends State<UpcomingScreen> {
  final app = AppState.instance;
  List<(MediaItem, NextAir)>? _items;

  @override
  void initState() {
    super.initState();
    unawaited(loadUpcoming(app).then((v) {
      if (mounted) setState(() => _items = v);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;
    final loc = MaterialLocalizations.of(context);
    final items = _items;
    Widget body;
    if (!app.tmdb.enabled) {
      body = _note(ar
          ? 'مواعيد الحلقات الجاية بتيجي من TMDB. شغّله من الإعدادات الأول.'
          : 'Air dates come from TMDB. Turn it on in Settings first.');
    } else if (items == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (items.isEmpty) {
      body = _note(ar
          ? 'مفيش حلقات جاية متعلن عنها للمسلسلات اللي بتتابعها.'
          : 'No upcoming episodes announced for the shows you follow.');
    } else {
      final children = <Widget>[];
      DateTime? last;
      for (final (m, n) in items) {
        if (last == null || n.date != last) {
          last = n.date;
          children.add(Padding(
            padding: const EdgeInsets.fromLTRB(Space.s250, Space.s250, Space.s250, Space.s100),
            child: Text(loc.formatFullDate(n.date),
                style: TypeScale.label.copyWith(color: kMuted)),
          ));
        }
        final se = n.season != null && n.episode != null
            ? (ar ? 'الموسم ${n.season} · الحلقة ${n.episode}' : 'Season ${n.season} · Episode ${n.episode}')
            : '';
        children.add(ListTile(
          minTileHeight: 64,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.s250, vertical: Space.s050),
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(Radii.s),
            child: SizedBox(width: 44, height: 64, child: NetImage(m.image, fit: BoxFit.cover, decodeWidth: 88)),
          ),
          title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text([se, if ((n.name ?? '').isNotEmpty) n.name!].where((t) => t.isNotEmpty).join(' · '),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: kMuted)),
          onTap: () => openItem(context, m),
        ));
      }
      body = ListView(padding: const EdgeInsets.only(bottom: Space.s500), children: children);
    }
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: Text(ar ? 'الحلقات الجاية' : 'Coming up')),
      body: body,
    );
  }

  Widget _note(String text) => Center(
        child: Padding(
          padding: const EdgeInsets.all(Space.s400),
          child: Text(text, textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
        ),
      );
}
