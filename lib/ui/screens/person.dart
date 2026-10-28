import 'package:flutter/material.dart';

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
  List<MediaItem> _movies = const [];
  List<MediaItem> _series = const [];
  bool _bioOpen = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final id = widget.member.id;
    if (id == null) {
      setState(() => _loading = false);
      return;
    }
    final info = await app.tmdb.person(id, app.locale.languageCode);
    if (!mounted) return;
    setState(() {
      _info = info;
      _loading = false;
      if (info != null) {
        _movies = app.tmdb.inLibrary(info.movies.take(80).toList(), MediaKind.movie, max: 40);
        _series = app.tmdb.inLibrary(info.shows.take(80).toList(), MediaKind.series, max: 40);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final m = widget.member;
    final info = _info;
    final photo = info?.photo ?? m.photo;

    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0),
      extendBodyBehindAppBar: true,
      body: ListView(
      controller: _sc,
        padding: const EdgeInsets.fromLTRB(40, 80, 40, 60),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: SizedBox(
                  width: 220,
                  height: 320,
                  child: photo == null
                      ? Container(
                          color: kSurface2,
                          alignment: Alignment.center,
                          child: const Icon(Icons.person_rounded, size: 80, color: kMuted),
                        )
                      : NetImage(photo, decodeWidth: 220, alignment: Alignment.topCenter),
                ),
              ),
              const SizedBox(width: 32),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(info?.name ?? m.name,
                        style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900)),
                    if (m.character != null)
                      Text('${s.ar ? 'بدور' : 'as'} ${m.character}',
                          style: const TextStyle(color: kMuted, fontSize: 15)),
                    const SizedBox(height: 14),
                    Wrap(spacing: 18, runSpacing: 6, children: [
                      if (info?.department != null) _meta(Icons.work_outline_rounded, info!.department!),
                      if (info?.birthday != null) _meta(Icons.cake_outlined, info!.birthday!),
                      if (info?.place != null) _meta(Icons.place_outlined, info!.place!),
                    ]),
                    const SizedBox(height: 16),
                    if (_loading)
                      CircularProgressIndicator(color: kAccent)
                    else if (info?.bio != null) ...[
                      Text(
                        info!.bio!,
                        maxLines: _bioOpen ? null : 6,
                        overflow: _bioOpen ? null : TextOverflow.fade,
                        style: const TextStyle(fontSize: 15, height: 1.7, color: Color(0xE6FFFFFF)),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _bioOpen = !_bioOpen),
                        child: Text(_bioOpen ? (s.ar ? 'أقل' : 'Less') : (s.ar ? 'اقرأ المزيد' : 'Read more'),
                            style: TextStyle(color: kAccent)),
                      ),
                    ] else if (!app.tmdb.enabled)
                      Text(s.ar ? 'ضيف مفتاح TMDB من الإعدادات عشان تظهر تفاصيل الممثلين.'
                              : 'Add a TMDB key in Settings to see actor details.',
                          style: const TextStyle(color: kMuted)),
                  ],
                ),
              ),
            ],
          ),
          if (_series.isNotEmpty) _row(s.ar ? 'مسلسلاته في اشتراكك' : 'Series in your library', _series),
          if (_movies.isNotEmpty) _row(s.ar ? 'أفلامه في اشتراكك' : 'Movies in your library', _movies),
          if (!_loading && info != null && _series.isEmpty && _movies.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 30),
              child: Text(s.ar ? 'مفيش أعمال ليه في اشتراكك حالياً' : 'None of their work is in your library yet',
                  style: const TextStyle(color: kMuted)),
            ),
        ],
      ),
    );
  }

  Widget _meta(IconData i, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(i, size: 17, color: kMuted),
        const SizedBox(width: 6),
        Text(t, style: const TextStyle(color: Color(0xD9FFFFFF))),
      ]);

  Widget _row(String title, List<MediaItem> items) => Padding(
        padding: const EdgeInsets.only(top: 34),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 14),
            Wrap(
              spacing: 16,
              runSpacing: 20,
              children: [
                for (final it in items)
                  SizedBox(
                    width: 160,
                    height: 290,
                    child: PosterCard(item: it, onTap: () => openItem(context, it)),
                  ),
              ],
            ),
          ],
        ),
      );
}
