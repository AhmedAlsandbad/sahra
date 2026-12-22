import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart';

import '../../core/normalize.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/tmdb.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/cards.dart';
import '../widgets/smooth_scroll.dart';

/// Actor page (Chillio style): photo, bio, and their work in your library.
class PersonScreen extends StatefulWidget {
  final CastMember member;
  const PersonScreen({super.key, required this.member});

  @override
  State<PersonScreen> createState() => _PersonScreenState();
}

class _PersonScreenState extends State<PersonScreen> {
  final _sc = SmoothScrollController();
  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  final app = AppState.instance;
  PersonInfo? _info;
  bool _loading = true;
  bool _error = false;
  List<MediaItem> _movies = const [];
  List<MediaItem> _series = const [];
  List<TmdbRef> _elsewhere = const [];
  bool _bioOpen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    final id = widget.member.id;
    if (id == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = false;
    });
    PersonInfo? info;
    try {
      info = await app.tmdb.person(id, app.locale.languageCode, force: force);
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _info = info;
      _loading = false;
      // Enabled but nothing came back (not found / bad key): offer a
      // retry that bypasses the cached miss.
      _error = info == null && app.tmdb.enabled;
      if (info != null) {
        _movies = app.tmdb.inLibrary(info.movies.take(80).toList(), MediaKind.movie, max: 40);
        _series = app.tmdb.inLibrary(info.shows.take(80).toList(), MediaKind.series, max: 40);
        _elsewhere = otherWork(info, {for (final m in [..._movies, ..._series]) if (m.tmdb != null) m.tmdb!},
            {for (final m in [..._movies, ..._series]) normalizeForSearch(cleanTitle(m.name))});
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = widget.member;
    final info = _info;
    final photo = info?.photo ?? m.photo;
    final width = MediaQuery.sizeOf(context).width;
    final compact = width < 600;
    final side = compact ? 20.0 : 40.0;

    // Known-for: department + best-known titles (in-library first).
    final knownTitles = <String>[
      for (final it in [..._movies, ..._series].take(3)) it.title,
      if (_movies.isEmpty && _series.isEmpty)
        for (final r in [...?info?.movies, ...?info?.shows].take(3)) r.title,
    ];
    final knownFor = [
      if (info?.department != null) info!.department!,
      if (knownTitles.isNotEmpty)
        '${s.ar ? 'معروف بـ' : 'Known for'} ${knownTitles.join(s.ar ? '، ' : ', ')}',
    ].join(' · ');

    final photoWidget = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: SizedBox(
        width: compact ? 160 : 220,
        height: compact ? 232 : 320,
        child: photo == null
            ? Container(
                color: kSurface2,
                alignment: Alignment.center,
                child: Icon(Icons.person_rounded, size: 80, color: kMuted),
              )
            : NetImage(photo, decodeWidth: 220, alignment: Alignment.topCenter),
      ),
    );
    final textColumn = Column(
      crossAxisAlignment: compact ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Text(info?.name ?? m.name,
            textAlign: compact ? TextAlign.center : null,
            style: TextStyle(fontSize: compact ? 28 : 34, fontWeight: FontWeight.w700)),
        if (m.character != null)
          Text('${s.ar ? 'بدور' : 'as'} ${m.character}',
              style: TextStyle(color: kMuted, fontSize: 15)),
        if (knownFor.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(knownFor,
              textAlign: compact ? TextAlign.center : null,
              style: TextStyle(color: kAccent, fontSize: 14, fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 14),
        Wrap(
          spacing: 18,
          runSpacing: 6,
          alignment: compact ? WrapAlignment.center : WrapAlignment.start,
          children: [
            if (info?.birthday != null) _meta(Icons.cake_outlined, info!.birthday!),
            if (info?.place != null) _meta(Icons.place_outlined, info!.place!),
          ],
        ),
        const SizedBox(height: 16),
        if (_loading)
          CircularProgressIndicator(color: kAccent)
        else if (_error) ...[
          Text(s.loadFailed,
              textAlign: compact ? TextAlign.center : null,
              style: TextStyle(color: kMuted, fontSize: 15)),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () => _load(force: true),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: Text(s.retry),
          ),
        ] else if (info?.bio != null) ...[
          Text(
            info!.bio!,
            maxLines: _bioOpen ? null : 6,
            overflow: _bioOpen ? null : TextOverflow.fade,
            style: TextStyle(fontSize: 15, height: 1.7, color: kText.withValues(alpha: 0.9)),
          ),
          TextButton(
            onPressed: () => setState(() => _bioOpen = !_bioOpen),
            child: Text(_bioOpen ? (s.ar ? 'أقل' : 'Less') : (s.ar ? 'اقرأ المزيد' : 'Read more'),
                style: TextStyle(color: kAccent)),
          ),
        ] else if (!app.tmdb.enabled)
          Text(s.ar ? 'ضيف مفتاح TMDB من الإعدادات عشان تظهر تفاصيل الممثلين.'
                  : 'Add a TMDB key in Settings to see actor details.',
              style: TextStyle(color: kMuted)),
      ],
    );

    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      extendBodyBehindAppBar: true,
      body: ListView(
        controller: _sc,
        padding: EdgeInsets.fromLTRB(side, 80, side, 60),
        children: [
          if (compact)
            Column(children: [photoWidget, const SizedBox(height: 20), textColumn])
          else
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                photoWidget,
                const SizedBox(width: 32),
                Expanded(child: textColumn),
              ],
            ),
          if (_series.isNotEmpty)
            _row(s.ar ? 'مسلسلاته في اشتراكك' : 'Series in your library', _series),
          if (_movies.isNotEmpty)
            _row(s.ar ? 'أفلامه في اشتراكك' : 'Movies in your library', _movies),
          if (!_loading && info != null && _series.isEmpty && _movies.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 30),
              child: Text(s.ar ? 'مفيش أعمال ليه في اشتراكك حالياً' : 'None of their work is in your library yet',
                  style: TextStyle(color: kMuted)),
            ),
          if (_elsewhere.isNotEmpty) _otherRow(s, _elsewhere),
        ],
      ),
    );
  }

  Widget _meta(IconData i, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 17, color: kMuted),
        const SizedBox(width: 6),
        Text(t, style: TextStyle(color: kText.withValues(alpha: 0.85))),
      ]);

  /// The rest of their work (Chillio style): poster, title and year, shown
  /// for reference only since it isn't in any playlist.
  Widget _otherRow(S s, List<TmdbRef> refs) => Padding(
        key: const Key('person-other-work'),
        padding: const EdgeInsets.only(top: 34),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s.ar ? 'أعمال تانية ليه' : 'More of their work',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(s.ar ? 'مش موجودة في قوايمك' : 'Not in your playlists',
                style: TextStyle(color: kMuted, fontSize: 13)),
            const SizedBox(height: 14),
            SizedBox(
              height: 270,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: refs.length,
                separatorBuilder: (_, __) => const SizedBox(width: 16),
                itemBuilder: (context, i) {
                  final r = refs[i];
                  return SizedBox(
                    key: ValueKey('person-other:${r.id}'),
                    width: 140,
                    child: Tooltip(
                      message: s.ar ? 'مش موجود في قوايمك' : 'Not in your playlists',
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: SizedBox(
                            width: 140,
                            height: 210,
                            child: Opacity(
                              opacity: 0.75,
                              child: r.poster == null
                                  ? Container(
                                      color: kSurface2,
                                      alignment: Alignment.center,
                                      padding: const EdgeInsets.all(10),
                                      child: Text(r.title,
                                          textAlign: TextAlign.center,
                                          style: TextStyle(color: kMuted, fontSize: 13)),
                                    )
                                  : NetImage(r.poster!, decodeWidth: 140),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        if (r.year != null)
                          Text(r.year!, style: TextStyle(color: kMuted, fontSize: 12)),
                      ]),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );

  /// Filmography shelf: horizontal scroll, in-library titles only.
  Widget _row(String title, List<MediaItem> items) => Padding(
        padding: const EdgeInsets.only(top: 34),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 14),
            SizedBox(
              height: 290,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(width: 16),
                itemBuilder: (context, i) => SizedBox(
                  key: ValueKey('person:${items[i].kind.key}:${items[i].id}'),
                  width: 160,
                  child: PosterCard(item: items[i], onTap: () => openItem(context, items[i])),
                ),
              ),
            ),
          ],
        ),
      );
}

/// Their best-known titles that aren't already shown from the library,
/// most popular first, without duplicates.
@visibleForTesting
List<TmdbRef> otherWork(PersonInfo info, Set<String> libraryTmdb, Set<String> libraryNames, {int max = 30}) {
  final out = <TmdbRef>[];
  final seen = <int>{};
  final all = [...info.movies, ...info.shows]..sort((a, b) => b.popularity.compareTo(a.popularity));
  for (final r in all) {
    if (out.length >= max) break;
    if (!seen.add(r.id) || libraryTmdb.contains('${r.id}')) continue;
    if (libraryNames.contains(normalizeForSearch(cleanTitle(r.title)))) continue;
    out.add(r);
  }
  return out;
}
