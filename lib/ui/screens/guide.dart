import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../../core/bidi.dart';

/// TiviMate-style TV guide: channels down the side, programmes on a timeline.
class GuideScreen extends StatefulWidget {
  final String title;
  final List<MediaItem> channels;
  const GuideScreen({super.key, required this.title, required this.channels});

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends State<GuideScreen> {
  final app = AppState.instance;
  static const _rowH = 68.0;
  static const _headH = 38.0;
  static const _leftW = 230.0;
  static const _pxPerMin = 4.4;
  static const _pageSize = 100;

  late final DateTime _from;
  late final DateTime _to;
  late List<MediaItem> _channels;
  int _page = 0;
  int _loadGeneration = 0;
  bool _loading = true;
  int get _pageCount => (widget.channels.length + _pageSize - 1) ~/ _pageSize;

  final _vLeft = ScrollController();
  final _vRight = ScrollController();
  final _h = ScrollController();
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _channels = widget.channels.take(_pageSize).toList();
    final now = DateTime.now();
    _from = DateTime(now.year, now.month, now.day, now.hour, now.minute < 30 ? 0 : 30)
        .subtract(const Duration(minutes: 30));
    _to = _from.add(const Duration(hours: 9));
    _vLeft.addListener(() => _sync(_vLeft, _vRight));
    _vRight.addListener(() => _sync(_vRight, _vLeft));
    _load();
  }

  void _sync(ScrollController a, ScrollController b) {
    if (_syncing || !b.hasClients) return;
    _syncing = true;
    b.jumpTo(a.offset.clamp(0, b.position.maxScrollExtent));
    _syncing = false;
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final channels = List<MediaItem>.of(_channels);
    final acc = app.account;
    if (acc != null) {
      try {
        await refreshEpgInBackground(app.db.path, acc, channels.map((c) => c.id).toList());
      } catch (_) {}
    }
    if (mounted && generation == _loadGeneration) setState(() => _loading = false);
  }

  void _goToPage(int page) {
    if (page < 0 || page >= _pageCount || page == _page) return;
    setState(() {
      _page = page;
      _channels = widget.channels.skip(page * _pageSize).take(_pageSize).toList();
      _loading = true;
    });
    if (_vLeft.hasClients) _vLeft.jumpTo(0);
    if (_vRight.hasClients) _vRight.jumpTo(0);
    _load();
  }

  @override
  void dispose() {
    _vLeft.dispose();
    _vRight.dispose();
    _h.dispose();
    super.dispose();
  }

  double _x(DateTime t) => t.difference(_from).inSeconds / 60 * _pxPerMin;

  String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final totalW = _x(_to);
    final now = DateTime.now();
    final compact = MediaQuery.sizeOf(context).width < 600;
    final leftWidth = compact ? 120.0 : _leftW;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: kSurface,
        title: Text('${s.ar ? 'دليل البرامج' : 'TV guide'} · ${widget.title}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800)),
        actions: [
          if (_pageCount > 1) ...[
            IconButton(
              tooltip: s.ar ? 'القنوات السابقة' : 'Previous channels',
              onPressed: _page > 0 ? () => _goToPage(_page - 1) : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Text('${_page + 1}/$_pageCount'),
            IconButton(
              tooltip: s.ar ? 'القنوات التالية' : 'Next channels',
              onPressed: _page + 1 < _pageCount ? () => _goToPage(_page + 1) : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
          if (_loading)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: kAccent)),
            ),
          IconButton(
            tooltip: s.ar ? 'دلوقتي' : 'Now',
            icon: const Icon(Icons.schedule_rounded),
            onPressed: () => _h.hasClients ? _h.animateTo((_x(now) - 120).clamp(0, _h.position.maxScrollExtent),
                duration: const Duration(milliseconds: 400), curve: Curves.easeOutCubic) : null,
          ),
        ],
      ),
      body: Directionality(
        // Time always flows left → right.
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            // ---- channel column
            SizedBox(
              width: leftWidth,
              child: Column(children: [
                SizedBox(height: _headH),
                Expanded(
                  child: ListView.builder(
                    controller: _vLeft,
                    itemExtent: _rowH,
                    itemCount: _channels.length,
                    itemBuilder: (c, i) {
                      final ch = _channels[i];
                      return InkWell(
                        onTap: () => playLive(context, ch, list: _channels),
                        child: Container(
                          padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
                          decoration: BoxDecoration(
                            color: kSurface,
                            border: Border(bottom: BorderSide(color: kStroke), right: BorderSide(color: kStroke)),
                          ),
                          child: Row(children: [
                            SizedBox(width: compact ? 32 : 54, height: 40, child: NetImage(ch.image, fit: BoxFit.contain, decodeWidth: 60)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: BidiText(ch.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                            ),
                          ]),
                        ),
                      );
                    },
                  ),
                ),
              ]),
            ),
            // ---- timeline
            Expanded(
              child: SingleChildScrollView(
                controller: _h,
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: totalW,
                  child: Stack(children: [
                    Column(children: [
                      SizedBox(
                        height: _headH,
                        child: Stack(children: [
                          for (var t = _from; t.isBefore(_to); t = t.add(const Duration(minutes: 30)))
                            Positioned(
                              left: _x(t),
                              top: 0,
                              bottom: 0,
                              child: Padding(
                                padding: const EdgeInsets.only(left: 6, top: 10),
                                child: Text(_hm(t), style: const TextStyle(color: kMuted, fontSize: 12)),
                              ),
                            ),
                        ]),
                      ),
                      Expanded(
                        child: ListView.builder(
                          controller: _vRight,
                          itemExtent: _rowH,
                          itemCount: _channels.length,
                          itemBuilder: (c, i) => _ProgramRow(
                            channel: _channels[i],
                            programs: app.epg.forChannel(_channels[i].id, _from, _to),
                            x: _x,
                            from: _from,
                            to: _to,
                            now: now,
                            onTap: () => playLive(context, _channels[i], list: _channels),
                          ),
                        ),
                      ),
                    ]),
                    // now line
                    Positioned(
                      left: _x(now),
                      top: 0,
                      bottom: 0,
                      child: IgnorePointer(child: Container(width: 2, color: kAccent)),
                    ),
                  ]),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgramRow extends StatelessWidget {
  final MediaItem channel;
  final List<EpgProgram> programs;
  final double Function(DateTime) x;
  final DateTime from;
  final DateTime to;
  final DateTime now;
  final VoidCallback onTap;

  const _ProgramRow({
    required this.channel,
    required this.programs,
    required this.x,
    required this.from,
    required this.to,
    required this.now,
    required this.onTap,
  });

  String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (programs.isEmpty) {
      return Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kStroke))),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 12),
        child: Text(S.of(context).ar ? 'مفيش دليل برامج للقناة دي' : 'No guide data',
            style: const TextStyle(color: kMuted, fontSize: 12)),
      );
    }
    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kStroke))),
      child: Stack(children: [
        for (final p in programs)
          Positioned(
            left: x(p.start.isBefore(from) ? from : p.start),
            width: (x(p.end.isAfter(to) ? to : p.end) - x(p.start.isBefore(from) ? from : p.start)).clamp(2, 100000).toDouble(),
            top: 4,
            bottom: 4,
            child: Tooltip(
              message: p.description ?? p.title,
              waitDuration: const Duration(milliseconds: 600),
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 1.5),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: p.isLiveAt(now) ? kAccent.withValues(alpha: 0.22) : kSurface2,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: p.isLiveAt(now) ? kAccent.withValues(alpha: 0.6) : kStroke),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      BidiText(p.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                      Text('${_hm(p.start)} – ${_hm(p.end)}',
                          maxLines: 1, style: const TextStyle(fontSize: 11, color: kMuted)),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}
