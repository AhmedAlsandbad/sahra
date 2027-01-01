import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../core/tokens.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart' show fmtClock, resumeEntry;
import '../widgets/cached_image.dart';

enum _Kind { all, movies, series }

enum _Since { all, week, month }

/// Everything watched or started on this playlist, newest first, grouped by
/// day, loaded a page at a time, with search, a movies/series filter, a
/// date filter and delete for one entry. Removing a title from Continue
/// Watching keeps it here.
class WatchHistoryScreen extends StatefulWidget {
  const WatchHistoryScreen({super.key});

  static String dayLabel(DateTime d, DateTime now, bool ar, MaterialLocalizations loc) {
    final today = DateTime(now.year, now.month, now.day);
    final diff = today.difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff == 0) return ar ? 'النهارده' : 'Today';
    if (diff == 1) return ar ? 'امبارح' : 'Yesterday';
    return loc.formatMediumDate(d);
  }

  @override
  State<WatchHistoryScreen> createState() => _WatchHistoryScreenState();
}

class _WatchHistoryScreenState extends State<WatchHistoryScreen> {
  static const _page = 100;
  final app = AppState.instance;
  final _rows = <ProgressEntry>[];
  bool _more = true;
  String _query = '';
  _Kind _kind = _Kind.all;
  _Since _since = _Since.all;
  final _scroll = ScrollController();
  Timer? _searchDebounce;
  bool _loadingMore = false;

  @override
  void initState() {
    super.initState();
    app.progressTick.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    app.progressTick.removeListener(_reload);
    _searchDebounce?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  List<ProgressEntry> _fetch(int offset, int limit) => app.progress.history(
        limit: limit,
        offset: offset,
        query: _query,
        kind: switch (_kind) { _Kind.all => null, _Kind.movies => 'movie', _Kind.series => 'episode' },
        since: switch (_since) {
          _Since.all => null,
          _Since.week => DateTime.now().subtract(const Duration(days: 7)),
          _Since.month => DateTime.now().subtract(const Duration(days: 30)),
        },
      );

  /// Reloads as many rows as are shown (at least one page), so a change
  /// elsewhere doesn't throw away the pages already scrolled.
  void _reload() {
    if (!mounted) return;
    final want = _rows.length < _page ? _page : _rows.length;
    final rows = _fetch(0, want + 1);
    setState(() {
      _more = rows.length > want;
      _rows
        ..clear()
        ..addAll(rows.take(want));
    });
  }

  /// One page at a time, never after the page closed.
  void _loadMore() {
    if (!mounted || !_more || _loadingMore) return;
    _loadingMore = true;
    try {
      final rows = _fetch(_rows.length, _page + 1);
      setState(() {
        _more = rows.length > _page;
        _rows.addAll(rows.take(_page));
      });
    } finally {
      _loadingMore = false;
    }
  }

  /// A new filter or search starts from the top.
  void _refilter() {
    _rows.clear();
    _reload();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// Deleting also drops the resume point, so it can be undone for a moment.
  void _delete(ProgressEntry e) {
    app.progress.remove(e.key);
    app.bumpProgress(); // reloads through progressTick
    final ar = S.of(context).ar;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(ar ? 'اتمسح «${e.title}» من السجل' : 'Removed "${e.title}" from history'),
        action: SnackBarAction(
          label: ar ? 'تراجع' : 'Undo',
          onPressed: () {
            app.progress.save(e);
            app.bumpProgress();
          },
        ),
      ));
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;
    final loc = MaterialLocalizations.of(context);
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(backgroundColor: Colors.transparent, elevation: 0, title: Text(ar ? 'سجل المشاهدة' : 'Watch history')),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.s250, Space.s050, Space.s250, Space.s100),
          child: Wrap(spacing: Space.s150, runSpacing: Space.s100, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 260,
              child: TextField(
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  hintText: ar ? 'دوّر في السجل' : 'Search history',
                ),
                onChanged: (v) {
                  _query = v;
                  // Wait for a pause in typing before searching.
                  _searchDebounce?.cancel();
                  _searchDebounce = Timer(const Duration(milliseconds: 250), _refilter);
                },
              ),
            ),
            SegmentedButton<_Kind>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: _Kind.all, label: Text(ar ? 'الكل' : 'All')),
                ButtonSegment(value: _Kind.movies, label: Text(ar ? 'أفلام' : 'Movies')),
                ButtonSegment(value: _Kind.series, label: Text(ar ? 'مسلسلات' : 'Series')),
              ],
              selected: {_kind},
              onSelectionChanged: (v) {
                _kind = v.first;
                _refilter();
              },
            ),
            SegmentedButton<_Since>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: _Since.all, label: Text(ar ? 'أي وقت' : 'Any time')),
                ButtonSegment(value: _Since.week, label: Text(ar ? '٧ أيام' : '7 days')),
                ButtonSegment(value: _Since.month, label: Text(ar ? '٣٠ يوم' : '30 days')),
              ],
              selected: {_since},
              onSelectionChanged: (v) {
                _since = v.first;
                _refilter();
              },
            ),
          ]),
        ),
        Expanded(
          child: _rows.isEmpty
              ? Center(child: Text(ar ? 'مفيش حاجة هنا.' : 'Nothing here.', style: TextStyle(color: kMuted)))
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.only(bottom: Space.s500),
                  itemCount: _rows.length + (_more ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i >= _rows.length) {
                      // Reaching the end loads the next page.
                      WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
                      return const Padding(
                        padding: EdgeInsets.all(Space.s200),
                        child: Center(child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                      );
                    }
                    final e = _rows[i];
                    final day = WatchHistoryScreen.dayLabel(DateTime.fromMillisecondsSinceEpoch(e.updatedAt), now, ar, loc);
                    final prevDay = i == 0
                        ? null
                        : WatchHistoryScreen.dayLabel(
                            DateTime.fromMillisecondsSinceEpoch(_rows[i - 1].updatedAt), now, ar, loc);
                    final row = _HistoryRow(key: ValueKey(e.key), entry: e, ar: ar, onDelete: () => _delete(e));
                    if (day == prevDay) return row;
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(Space.s250, Space.s250, Space.s250, Space.s100),
                        child: Text(day, style: TypeScale.label.copyWith(color: kMuted)),
                      ),
                      row,
                    ]);
                  },
                ),
        ),
      ]),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final ProgressEntry entry;
  final bool ar;
  final VoidCallback onDelete;
  const _HistoryRow({super.key, required this.entry, required this.ar, required this.onDelete});

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final state = e.watched
        ? (ar ? 'اتشاف' : 'Watched')
        : (ar ? 'وقفت عند ${fmtClock(e.positionMs)}' : 'Stopped at ${fmtClock(e.positionMs)}');
    final sub = [if ((e.subtitle ?? '').isNotEmpty) e.subtitle!, state].join(' · ');
    return ListTile(
      minTileHeight: 64,
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.s250, vertical: Space.s050),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(Radii.s),
        child: SizedBox(
          width: 44,
          height: 64,
          child: (e.image ?? '').isEmpty
              ? ColoredBox(color: kText.withValues(alpha: 0.08))
              : NetImage(e.image!, fit: BoxFit.cover, decodeWidth: 88),
        ),
      ),
      title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: kMuted)),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (e.watched)
          Icon(Icons.check_circle_rounded, color: kAccent, size: 20)
        else
          SizedBox(
            width: 44,
            child: LinearProgressIndicator(value: e.fraction, minHeight: 3, borderRadius: BorderRadius.circular(2)),
          ),
        IconButton(
          tooltip: ar ? 'امسح من السجل' : 'Delete from history',
          icon: const Icon(Icons.delete_outline_rounded, size: 20),
          onPressed: onDelete,
        ),
      ]),
      onTap: () => resumeEntry(context, e, fromStart: e.watched),
    );
  }
}
