import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart' show fmtClock, resumeEntry;
import '../widgets/cached_image.dart';

/// Everything watched or started on this playlist, newest first, grouped
/// by day. Removing a title from Continue Watching keeps it here.
class WatchHistoryScreen extends StatelessWidget {
  const WatchHistoryScreen({super.key});

  static String dayLabel(DateTime d, DateTime now, bool ar) {
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(d.year, d.month, d.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return ar ? 'النهارده' : 'Today';
    if (diff == 1) return ar ? 'امبارح' : 'Yesterday';
    return MaterialLocalizations.of(_ctx!).formatMediumDate(d);
  }

  static BuildContext? _ctx;

  @override
  Widget build(BuildContext context) {
    _ctx = context;
    final s = S.of(context);
    final app = AppState.instance;
    final now = DateTime.now();
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text(s.ar ? 'سجل المشاهدة' : 'Watch history'),
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: app.progressTick,
        builder: (context, tick, child) {
          final rows = app.progress.history();
          if (rows.isEmpty) {
            return Center(
              child: Text(s.ar ? 'لسه مفيش حاجة اتشافت.' : 'Nothing watched yet.',
                  style: TextStyle(color: kMuted)),
            );
          }
          final children = <Widget>[];
          String? lastDay;
          for (final e in rows) {
            final at = DateTime.fromMillisecondsSinceEpoch(e.updatedAt);
            final day = dayLabel(at, now, s.ar);
            if (day != lastDay) {
              lastDay = day;
              children.add(Padding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                child: Text(day, style: TextStyle(color: kMuted, fontSize: 13, fontWeight: FontWeight.w600)),
              ));
            }
            children.add(_HistoryRow(entry: e, ar: s.ar));
          }
          return ListView(padding: const EdgeInsets.only(bottom: 40), children: children);
        },
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  final ProgressEntry entry;
  final bool ar;
  const _HistoryRow({required this.entry, required this.ar});

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final state = e.watched
        ? (ar ? 'اتشاف' : 'Watched')
        : (ar ? 'وقفت عند ${fmtClock(e.positionMs)}' : 'Stopped at ${fmtClock(e.positionMs)}');
    final sub = [if ((e.subtitle ?? '').isNotEmpty) e.subtitle!, state].join(' · ');
    return ListTile(
      minTileHeight: 64,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          width: 44,
          height: 64,
          child: (e.image ?? '').isEmpty
              ? ColoredBox(color: kText.withValues(alpha: 0.08))
              : NetImage(e.image!, fit: BoxFit.cover),
        ),
      ),
      title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: kMuted)),
      trailing: e.watched
          ? Icon(Icons.check_circle_rounded, color: kAccent, size: 20)
          : SizedBox(
              width: 44,
              child: LinearProgressIndicator(
                value: e.fraction,
                minHeight: 3,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
      onTap: () => resumeEntry(context, e, fromStart: e.watched),
    );
  }
}
