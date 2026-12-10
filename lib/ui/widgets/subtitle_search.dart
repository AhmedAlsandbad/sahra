import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/opensubtitles.dart';

/// Panel listing OpenSubtitles results (Arabic first, then English) for a
/// movie or episode. Picking one downloads the .srt into the app cache and
/// returns the file.
class SubtitleSearchPanel extends StatefulWidget {
  final String apiKey;
  final String title;
  final String? year;
  final String? tmdbId;
  final int? season;
  final int? episode;

  /// Pre-filled results (screenshots / tests); skips the network search.
  final List<SubtitleResult>? initialResults;

  const SubtitleSearchPanel({
    super.key,
    required this.apiKey,
    required this.title,
    this.year,
    this.tmdbId,
    this.season,
    this.episode,
    this.initialResults,
  });

  @override
  State<SubtitleSearchPanel> createState() => _SubtitleSearchPanelState();
}

class _SubtitleSearchPanelState extends State<SubtitleSearchPanel> {
  late final OpenSubtitles _api = OpenSubtitles(widget.apiKey);
  List<SubtitleResult>? _results;
  String? _error;
  int? _downloading;

  @override
  void initState() {
    super.initState();
    _results = widget.initialResults;
    if (_results == null) _search();
  }

  Future<void> _search() async {
    try {
      var r = await _api.search(
        tmdbId: widget.tmdbId,
        query: widget.title,
        year: widget.year,
        season: widget.season,
        episode: widget.episode,
      );
      // A provider TMDB id can be wrong: retry by title when it finds nothing.
      if (r.isEmpty && widget.tmdbId != null) {
        r = await _api.search(query: widget.title, year: widget.year, season: widget.season, episode: widget.episode);
      }
      if (mounted) setState(() => _results = r);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _pick(SubtitleResult r) async {
    setState(() => _downloading = r.fileId);
    try {
      final dir = await getTemporaryDirectory();
      final file = await _api.download(r.fileId, p.join(dir.path, 'sahra-subtitles'));
      if (mounted) Navigator.of(context).pop<File>(file);
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = null;
          _error = '$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final results = _results;
    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 520),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.s),
            child: Row(children: [
              const Icon(Icons.subtitles_outlined, color: kAccent),
              const SizedBox(width: Space.m),
              Expanded(
                child: Text(s.ar ? 'ترجمات أونلاين' : 'Online subtitles',
                    style: TypeScale.title.copyWith(color: kText)),
              ),
              Text('OpenSubtitles', style: TypeScale.caption.copyWith(color: kMuted)),
            ]),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xl, vertical: Space.s),
              child: Text(_error!, style: const TextStyle(color: kError)),
            ),
          if (results == null && _error == null)
            const Padding(padding: EdgeInsets.all(Space.xxl), child: Center(child: CircularProgressIndicator()))
          else if (results != null && results.isEmpty)
            Padding(
              padding: const EdgeInsets.all(Space.xxl),
              child: Text(s.noResults, textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
            )
          else if (results != null)
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: Space.l),
                itemCount: results.length,
                itemBuilder: (context, i) {
                  final r = results[i];
                  return ListTile(
                    leading: Container(
                      width: 40,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      decoration: BoxDecoration(
                        color: r.language == 'ar' ? kAccent.withValues(alpha: 0.16) : kSurface2,
                        borderRadius: BorderRadius.circular(Radii.s),
                        border: Border.all(color: r.language == 'ar' ? kAccent.withValues(alpha: 0.5) : kStroke),
                      ),
                      child: Text(r.language.toUpperCase(),
                          style: TypeScale.label.copyWith(color: r.language == 'ar' ? kAccent : kText)),
                    ),
                    title: Text('⁦${r.release}⁩', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      [
                        s.ar ? '${r.downloads} تحميل' : '${r.downloads} downloads',
                        if (r.hearingImpaired) s.ar ? 'لضعاف السمع' : 'Hearing impaired',
                      ].join(' · '),
                      style: TypeScale.caption.copyWith(color: kMuted),
                    ),
                    trailing: _downloading == r.fileId
                        ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download_rounded, color: kMuted),
                    onTap: _downloading == null ? () => _pick(r) : null,
                  );
                },
              ),
            ),
        ]),
      ),
    );
  }
}
