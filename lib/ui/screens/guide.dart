import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/stream_preview.dart';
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

  // Hover a channel for a moment to see it playing, muted, in a corner tile.
  final PreviewPlayer _preview = PreviewPlayer(idle: const Duration(minutes: 3));
  MediaItem? _previewChannel;
  Timer? _hoverTimer;
  Timer? _previewKeepAlive;
  int _maxConnections = 1;
  bool get _previewEnabled => app.db.getKv('seek_preview') != '0';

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
    if (_previewEnabled) {
      app.maxConnections().then((n) => _maxConnections = n);
    }
  }

  /// A second stream is fine when nothing else plays, or the account allows two.
  bool get _previewAllowed => _previewEnabled && (!app.isPlaying || _maxConnections >= 2);

  void _hover(MediaItem? ch) {
    _hoverTimer?.cancel();
    if (ch == null) {
      _hoverTimer = Timer(const Duration(milliseconds: 350), _stopPreview);
      return;
    }
    if (ch.id == _previewChannel?.id) {
      // Same channel, but the preview may have idle-expired under a
      // stationary cursor: reopen instead of leaving a dead tile.
      if (!_preview.isOpen) _startPreview(ch);
      return;
    }
    _hoverTimer = Timer(const Duration(milliseconds: 600), () => _startPreview(ch));
  }

  void _startPreview(MediaItem ch) {
    if (!mounted || !_previewAllowed || app.account == null) return;
    setState(() => _previewChannel = ch);
    unawaited(_preview.open(app.api.liveUrl(ch.id), live: true));
    // While the tile is on screen, keep it alive: touch well inside the
    // 3-minute idle window, and reopen if it expired anyway (e.g. the
    // open failed) so the tile never sits dead under the cursor.
    _previewKeepAlive?.cancel();
    _previewKeepAlive = Timer.periodic(const Duration(seconds: 30), (_) {
      final current = _previewChannel;
      if (!mounted || current == null) return;
      if (_preview.isOpen) {
        _preview.touch();
      } else if (_previewAllowed && app.account != null) {
        unawaited(_preview.open(app.api.liveUrl(current.id), live: true));
      }
    });
  }

  void _stopPreview() {
    _previewKeepAlive?.cancel();
    _previewKeepAlive = null;
    if (_previewChannel == null) return;
    if (mounted) setState(() => _previewChannel = null);
    unawaited(_preview.close());
  }

  /// Frees the preview's connection before the real player opens.
  Future<void> _play(MediaItem ch) async {
    _hoverTimer?.cancel();
    _previewKeepAlive?.cancel();
    _previewKeepAlive = null;
    if (_previewChannel != null || _preview.isOpen) {
      setState(() => _previewChannel = null);
      await _preview.close();
      // One-connection accounts: give the provider a moment to drop the
      // preview's stream, so the real one isn't refused as a second viewer.
      if (_maxConnections < 2) await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    if (mounted) playLive(context, ch, list: _channels);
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
    // The previewed channel belongs to the old page; don't keep streaming
    // it (and holding the connection) over the new one.
    _hoverTimer?.cancel();
    _stopPreview();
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
    _hoverTimer?.cancel();
    _previewKeepAlive?.cancel();
    _preview.dispose();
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
      backgroundColor: kBg,
      appBar: AppBar(
        backgroundColor: kBg,
        surfaceTintColor: Colors.transparent,
        title: Text('${s.ar ? 'دليل البرامج' : 'TV guide'} · ${widget.title}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700)),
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
      body: Stack(children: [
        Positioned.fill(child: Directionality(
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
                      return MouseRegion(
                        onEnter: (_) => _hover(ch),
                        onExit: (_) => _hover(null),
                        child: InkWell(
                        onTap: () => _play(ch),
                        child: Container(
                          padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 12),
                          decoration: BoxDecoration(
                            color: kSurface,
                            border: Border(bottom: BorderSide(color: kStroke), right: BorderSide(color: kStroke)),
                          ),
                          child: Row(children: [
                            if (!compact && ch.channelNum != null) ...[
                              SizedBox(
                                width: 28,
                                child: Text('${ch.channelNum}',
                                    textAlign: TextAlign.center,
                                    style: TypeScale.caption.copyWith(color: kMuted)),
                              ),
                              const SizedBox(width: 6),
                            ],
                            Container(
                              width: compact ? 36 : 50,
                              height: compact ? 36 : 40,
                              padding: const EdgeInsets.all(4),
                              decoration: BoxDecoration(
                                color: kInk,
                                borderRadius: BorderRadius.circular(Radii.s),
                                border: Border.all(color: kStroke),
                              ),
                              child: NetImage(ch.image, fit: BoxFit.contain, decodeWidth: 60, fallbackText: null),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: BidiText(ch.title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                            ),
                          ]),
                        ),
                      ));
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
                              child: Container(
                                padding: const EdgeInsets.only(left: 8, top: 10),
                                decoration: BoxDecoration(
                                  border: Border(left: BorderSide(color: kStroke.withValues(alpha: t.minute == 0 ? 1 : 0.5))),
                                ),
                                child: Text(_hm(t),
                                    style: TextStyle(
                                      color: t.minute == 0 ? kText : kMuted,
                                      fontSize: 12.5,
                                      fontWeight: t.minute == 0 ? FontWeight.w600 : FontWeight.w400,
                                    )),
                              ),
                            ),
                        ]),
                      ),
                      Expanded(
                        child: ListView.builder(
                          controller: _vRight,
                          itemExtent: _rowH,
                          itemCount: _channels.length,
                          itemBuilder: (c, i) => MouseRegion(
                            onEnter: (_) => _hover(_channels[i]),
                            onExit: (_) => _hover(null),
                            child: _ProgramRow(
                              channel: _channels[i],
                              programs: app.epg.forChannel(_channels[i].id, _from, _to),
                              x: _x,
                              from: _from,
                              to: _to,
                              now: now,
                              onTap: () => _play(_channels[i]),
                            ),
                          ),
                        ),
                      ),
                    ]),
                    // now line, with the time in a pill on the ruler
                    Positioned(
                      left: _x(now) - 1,
                      top: _headH - 8,
                      bottom: 0,
                      child: IgnorePointer(
                        child: Container(
                          width: 2,
                          decoration: BoxDecoration(
                            color: kAccent,
                            boxShadow: [BoxShadow(color: kAccent.withValues(alpha: 0.5), blurRadius: 8)],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: _x(now) - 26,
                      top: _headH - 22,
                      child: IgnorePointer(
                        child: Container(
                          width: 52,
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          decoration: BoxDecoration(color: kAccent, borderRadius: BorderRadius.circular(6)),
                          child: Text(_hm(now),
                              textAlign: TextAlign.center,
                              style: TextStyle(color: kOnAccent, fontSize: 11.5, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    ),
                  ]),
                ),
              ),
            ),
          ],
        ),
      )),
        PositionedDirectional(
          end: 20,
          bottom: 20,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: _previewChannel == null
                ? const SizedBox.shrink()
                : _PreviewTile(
                    key: ValueKey(_previewChannel!.id),
                    channel: _previewChannel!,
                    preview: _preview,
                    now: app.epg.forChannel(_previewChannel!.id, now, now.add(const Duration(minutes: 1))),
                    onEnter: () => _hoverTimer?.cancel(),
                    onExit: () => _hover(null),
                    onTap: () => _play(_previewChannel!),
                  ),
          ),
        ),
      ]),
    );
  }
}

/// The muted live preview in the guide's corner: video, channel and what's on.
class _PreviewTile extends StatelessWidget {
  final MediaItem channel;
  final PreviewPlayer preview;
  final List<EpgProgram> now;
  final VoidCallback onEnter;
  final VoidCallback onExit;
  final VoidCallback onTap;

  const _PreviewTile({
    super.key,
    required this.channel,
    required this.preview,
    required this.now,
    required this.onEnter,
    required this.onExit,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final onAir = now.isEmpty ? null : now.first.title;
    return MouseRegion(
      onEnter: (_) => onEnter(),
      onExit: (_) => onExit(),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 340,
          decoration: BoxDecoration(
            color: kSurface,
            borderRadius: BorderRadius.circular(Radii.m),
            border: Border.all(color: kStroke),
            boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 28, offset: Offset(0, 10))],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: PreviewVideo(
                preview: preview,
                placeholder: ColoredBox(
                  color: kInk,
                  child: Center(
                    child: SizedBox(
                      width: 72,
                      height: 72,
                      child: NetImage(channel.image, fit: BoxFit.contain, decodeWidth: 144, fallbackText: null),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 11),
              child: Row(children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(color: kAccent, borderRadius: BorderRadius.circular(5)),
                  child: Text('LIVE', style: TextStyle(color: kOnAccent, fontSize: 10.5, fontWeight: FontWeight.w800)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: BidiText(onAir == null ? channel.title : '${channel.title} · $onAir',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                ),
                const Icon(Icons.play_arrow_rounded, size: 20),
              ]),
            ),
          ]),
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
            style: TextStyle(color: kMuted, fontSize: 12)),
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
                child: _ProgramCell(program: p, now: now, hm: _hm),
              ),
            ),
          ),
      ]),
    );
  }
}

/// One programme block: past ones are dimmed, the current one is tinted
/// with the accent and filled up to "now", future ones are neutral.
class _ProgramCell extends StatelessWidget {
  final EpgProgram program;
  final DateTime now;
  final String Function(DateTime) hm;
  const _ProgramCell({required this.program, required this.now, required this.hm});

  @override
  Widget build(BuildContext context) {
    final p = program;
    final live = p.isLiveAt(now);
    final past = !live && p.end.isBefore(now);
    final total = p.end.difference(p.start).inSeconds;
    final done = live && total > 0 ? now.difference(p.start).inSeconds / total : 0.0;
    final radius = BorderRadius.circular(Radii.s);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      decoration: BoxDecoration(
        color: live ? kAccent.withValues(alpha: 0.10) : (past ? kSurface.withValues(alpha: 0.6) : kSurface2),
        borderRadius: radius,
        border: Border.all(color: live ? kAccent.withValues(alpha: 0.55) : kStroke.withValues(alpha: past ? 0.5 : 1)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(children: [
        if (live)
          FractionallySizedBox(
            widthFactor: done.clamp(0.0, 1.0),
            heightFactor: 1,
            child: ColoredBox(color: kAccent.withValues(alpha: 0.12)),
          ),
        if (live) Positioned(left: 0, top: 0, bottom: 0, child: Container(width: 3, color: kAccent)),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 10, 6),
          child: Opacity(
            opacity: past ? 0.5 : 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                BidiText(p.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: live ? FontWeight.w700 : FontWeight.w600, color: kText)),
                const SizedBox(height: 2),
                Text('${hm(p.start)} – ${hm(p.end)}',
                    maxLines: 1, style: TextStyle(fontSize: 11.5, color: live ? kAccent : kMuted)),
              ],
            ),
          ),
        ),
      ]),
    );
  }
}
