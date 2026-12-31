import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/minute_tick.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart';
import '../../data/xmltv.dart';
import '../../data/models.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/stream_preview.dart';
import '../widgets/ui_kit.dart';
import '../../core/bidi.dart';

/// TiviMate-style TV guide: channels down the side, programmes on a timeline.
class GuideScreen extends StatefulWidget {
  final String title;
  final List<MediaItem> channels;
  const GuideScreen({super.key, required this.title, required this.channels});

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

class _GuideScreenState extends State<GuideScreen> with WidgetsBindingObserver {
  final app = AppState.instance;
  static const _rowH = 68.0;
  static const _headH = 38.0;
  static const _leftW = 230.0;
  static const _pxPerMin = 4.4;
  static const _pageSize = 100;

  int _dayOffset = 0; // 0 = today, 1 = tomorrow
  late DateTime _from;
  DateTime get _to => _from.add(const Duration(hours: 9));
  late List<MediaItem> _channels;
  // Whole page's programmes, loaded in one batch query per page (never a
  // SELECT per row inside itemBuilder).
  Map<int, List<EpgProgram>> _programs = const {};
  Set<String> _reminderKeys = const {};
  String _filter = '';
  final _filterController = TextEditingController();
  Timer? _filterLoadTimer;
  int _page = 0;
  int _loadGeneration = 0;
  bool _loading = true;

  List<MediaItem> get _visible {
    final f = normalizeForSearch(_filter);
    if (f.isEmpty) return widget.channels;
    return widget.channels.where((c) => c.norm.contains(f)).toList();
  }

  int get _pageCount => (_visible.length + _pageSize - 1) ~/ _pageSize;
  bool get _emptyEpg => !_loading && _channels.isNotEmpty && _programs.values.every((p) => p.isEmpty);

  static String reminderKey(int channelId, EpgProgram p) => 'epg:$channelId:${p.start.millisecondsSinceEpoch}';

  // Hover a channel for a moment to see it playing, muted, in a corner tile.
  // Notifier, not setState: starting/stopping the preview must not rebuild
  // the whole guide (100 rows of programme cells).
  final PreviewPlayer _preview = PreviewPlayer(idle: const Duration(minutes: 3));
  final ValueNotifier<MediaItem?> _previewChannel = ValueNotifier(null);
  Timer? _hoverTimer;
  Timer? _previewKeepAlive;
  int _maxConnections = 1;
  bool get _previewEnabled => app.db.getKv('seek_preview') != '0';

  // Rebuild on the minute so the now line / live programme stay
  // current while the guide sits open.
  late final MinuteTicker _minuteTicker;

  final _vLeft = ScrollController();
  final _vRight = ScrollController();
  final _h = ScrollController();
  bool _syncing = false;

  /// Horizontal windowing: programme cells are only built for the slice
  /// of the 9-hour timeline near the viewport. The offset is bucketed
  /// (~300px steps) so rows rebuild on bucket changes, not per pixel.
  static const _bucketPx = 300.0;
  final ValueNotifier<int> _hBucket = ValueNotifier(0);

  void _onHScroll() {
    final bucket = (_h.offset / _bucketPx).floor();
    if (bucket != _hBucket.value) _hBucket.value = bucket;
  }

  @override
  void initState() {
    super.initState();
    _channels = widget.channels.take(_pageSize).toList();
    _from = _windowStart(0);
    _reminderKeys = app.prefs.reminderKeys;
    _reloadPrograms();
    _vLeft.addListener(() => _sync(_vLeft, _vRight));
    _vRight.addListener(() => _sync(_vRight, _vLeft));
    _h.addListener(_onHScroll);
    _load();
    _minuteTicker = MinuteTicker(_onMinute);
    WidgetsBinding.instance.addObserver(this);
    if (_previewEnabled) {
      app.maxConnections().then((n) => _maxConnections = n);
    }
  }

  /// A second stream is fine when nothing else plays, or the account allows
  /// two, and only while the guide is on screen and the app in front.
  bool get _previewAllowed =>
      _previewEnabled && _onScreen && (!app.isPlaying || _maxConnections >= 2);

  bool get _onScreen {
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return false;
    try {
      return TickerMode.getNotifier(context).value; // false under another page
    } catch (_) {
      return true;
    }
  }

  /// Minimised, hidden, locked or sent to the background: the preview stream
  /// stops at once instead of running on unseen.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _hoverTimer?.cancel();
      _stopPreview();
    }
  }

  void _hover(MediaItem? ch) {
    _hoverTimer?.cancel();
    if (ch == null) {
      _hoverTimer = Timer(const Duration(milliseconds: 350), _stopPreview);
      return;
    }
    if (ch.id == _previewChannel.value?.id) {
      // Same channel, but the preview may have idle-expired under a
      // stationary cursor: reopen instead of leaving a dead tile.
      if (!_preview.isOpen) _startPreview(ch);
      return;
    }
    _hoverTimer = Timer(const Duration(milliseconds: 600), () => _startPreview(ch));
  }

  void _startPreview(MediaItem ch) {
    if (!mounted || !_previewAllowed || app.account == null) return;
    _previewChannel.value = ch;
    unawaited(_preview.open(app.api.liveUrl(ch.id), live: true));
    // While the tile is on screen, keep it alive: touch well inside the
    // 3-minute idle window, and reopen if it expired anyway (e.g. the
    // open failed) so the tile never sits dead under the cursor.
    _previewKeepAlive?.cancel();
    _previewKeepAlive = Timer.periodic(const Duration(seconds: 30), (_) {
      final current = _previewChannel.value;
      if (!mounted || current == null) return;
      if (!_onScreen) {
        _stopPreview(); // covered by another page or the app left the front
        return;
      }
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
    if (_previewChannel.value == null) return;
    _previewChannel.value = null;
    unawaited(_preview.close());
  }

  /// Frees the preview's connection before the real player opens.
  Future<void> _play(MediaItem ch) async {
    _hoverTimer?.cancel();
    _previewKeepAlive?.cancel();
    _previewKeepAlive = null;
    if (_previewChannel.value != null || _preview.isOpen) {
      _previewChannel.value = null;
      await _preview.close();
      // One-connection accounts: give the provider a moment to drop the
      // preview's stream, so the real one isn't refused as a second viewer.
      if (_maxConnections < 2) await Future<void>.delayed(const Duration(milliseconds: 800));
    }
    // The whole guide list, not just the page on screen, so the player can
    // zap from channel 100 to 101 and back.
    if (mounted) playLive(context, ch, list: _visible);
  }

  void _sync(ScrollController a, ScrollController b) {
    if (_syncing || !b.hasClients) return;
    _syncing = true;
    b.jumpTo(a.offset.clamp(0, b.position.maxScrollExtent));
    _syncing = false;
  }

  /// The 9-hour window for [dayOffset]: today starts half an hour before
  /// the current half-hour; tomorrow is the same clock time +24h, so the
  /// evening stays in view when you plan ahead at night.
  DateTime _windowStart(int dayOffset) {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day, now.hour, now.minute < 30 ? 0 : 30)
        .subtract(const Duration(minutes: 30))
        .add(Duration(days: dayOffset));
  }

  void _reloadPrograms() {
    _programs = app.epg.forChannels(_channels.map((c) => c.id).toList(), _from, _to);
  }

  Future<void> _load({bool force = false}) async {
    final generation = ++_loadGeneration;
    final channels = List<MediaItem>.of(_channels);
    // The playlist and its database file are pinned together up front and
    // checked after every wait: a playlist switch mid-load must never fill
    // one playlist's guide from another's feed.
    final acc = app.account;
    final dbPath = app.db.path;
    bool same() => mounted && generation == _loadGeneration && identical(app.account, acc) && app.db.path == dbPath;
    if (acc != null) {
      try {
        final ids = channels.map((c) => c.id).toList();
        await refreshEpgInBackground(dbPath, acc, ids, force: force);
        if (!same()) return;
        // Channels the panel's per-channel guide left empty for the window
        // on screen (today or tomorrow): try its full XMLTV feed (and the
        // playlist's extra XMLTV address).
        final have = app.epg.forChannels(ids, _from, _to);
        if (have.values.any((p) => p.isEmpty)) {
          await fillFromXmltvInBackground(dbPath, acc, force: force);
        }
      } catch (_) {}
    }
    if (same()) {
      // Refresh ran on another isolate; drop the cards' now/next memo too.
      app.epg.invalidateCache();
      setState(() {
        _loading = false;
        _reloadPrograms();
      });
    }
  }

  void _setDay(int offset) {
    if (offset == _dayOffset) return;
    setState(() {
      _dayOffset = offset;
      _from = _windowStart(offset);
      _loading = true;
      _reloadPrograms();
    });
    if (_h.hasClients) _h.jumpTo(0);
    _load();
  }

  void _goNow() {
    if (_dayOffset != 0) {
      _setDay(0);
    } else {
      // After a long sleep or a new day the window can be hours old: move
      // it to now before scrolling to the now line.
      final fresh = _windowStart(0);
      if (fresh != _from) {
        setState(() {
          _from = fresh;
          _reloadPrograms();
        });
        if (_h.hasClients) _h.jumpTo(0);
        _load();
      }
    }
    final now = DateTime.now();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_h.hasClients) {
        _h.animateTo((_x(now) - 120).clamp(0, _h.position.maxScrollExtent),
            duration: const Duration(milliseconds: 400), curve: Curves.easeOutCubic);
      }
    });
  }

  void _onMinute() {
    if (!mounted) return;
    try {
      // A route above us (the player) turns TickerMode off: don't
      // rebuild the guide behind it.
      if (!TickerMode.getNotifier(context).value) return;
    } catch (_) {
      // No TickerMode ancestor (tests): treat as visible.
    }
    final now = DateTime.now();
    if (_dayOffset == 0 && (now.isBefore(_from) || now.isAfter(_to.subtract(const Duration(minutes: 30))))) {
      // Woke from sleep, or the evening ran past the window: follow now.
      setState(() {
        _from = _windowStart(0);
        _reloadPrograms();
      });
      if (_h.hasClients) _h.jumpTo(0);
      _load();
      return;
    }
    setState(() {});
  }

  void _setFilter(String v) {
    // The previewed channel may be filtered out; don't keep streaming
    // it (and holding the connection) over the filtered list.
    _hoverTimer?.cancel();
    _stopPreview();
    setState(() {
      _filter = v;
      _page = 0;
      _channels = _visible.take(_pageSize).toList();
      _reloadPrograms();
    });
    if (_vLeft.hasClients) _vLeft.jumpTo(0);
    if (_vRight.hasClients) _vRight.jumpTo(0);
    // Filtered-in channels may never have had their EPG fetched (the
    // guide only loads the page it first opened on). Fetch theirs,
    // debounced so typing doesn't spawn a refresh per keystroke;
    // already-fresh channels are skipped by the repo.
    _filterLoadTimer?.cancel();
    if (_channels.isNotEmpty) {
      _filterLoadTimer = Timer(const Duration(milliseconds: 400), () {
        if (!mounted || _channels.isEmpty) return;
        setState(() => _loading = true);
        _load();
      });
    }
  }

  void _clearFilter() {
    _filterController.clear();
    _setFilter('');
  }

  void _goToPage(int page) {
    if (page < 0 || page >= _pageCount || page == _page) return;
    // The previewed channel belongs to the old page; don't keep streaming
    // it (and holding the connection) over the new one.
    _hoverTimer?.cancel();
    _stopPreview();
    setState(() {
      _page = page;
      _channels = _visible.skip(page * _pageSize).take(_pageSize).toList();
      _loading = true;
      _reloadPrograms();
    });
    if (_vLeft.hasClients) _vLeft.jumpTo(0);
    if (_vRight.hasClients) _vRight.jumpTo(0);
    _load();
  }

  void _toggleReminder(MediaItem ch, EpgProgram p) {
    app.prefs.toggleReminder(reminderKey(ch.id, p), p.title, p.start, ch.id, channelTitle: ch.title);
    app.armReminders();
    setState(() => _reminderKeys = app.prefs.reminderKeys);
  }

  /// Tap a programme: live plays straight away; past/future opens details
  /// with a reminder toggle (future) and a watch-channel action.
  void _tapProgram(MediaItem ch, EpgProgram p) {
    if (p.isLiveAt(DateTime.now())) {
      _play(ch);
      return;
    }
    final s = S.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: kSurface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final now = DateTime.now();
          final future = p.start.isAfter(now);
          final reminded = _reminderKeys.contains(reminderKey(ch.id, p));
          final mins = p.end.difference(p.start).inMinutes;
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 18, 24, 24),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Container(
                    width: 52,
                    height: 44,
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(
                      color: kInk,
                      borderRadius: BorderRadius.circular(Radii.s),
                      border: Border.all(color: kStroke),
                    ),
                    child: NetImage(ch.image, fit: BoxFit.contain, decodeWidth: 104, fallbackText: null),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      BidiText(p.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 2),
                      BidiText(ch.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: kMuted)),
                    ]),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: future ? kSurface2 : kInk,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: kStroke),
                    ),
                    child: Text(
                      future
                          ? (s.ar ? 'يبدأ ${_startsIn(p.start, now, ar: true)}' : 'Starts ${_startsIn(p.start, now, ar: false)}')
                          : (s.ar ? 'انتهى' : 'Ended'),
                      style: TextStyle(color: future ? kAccent : kMuted, fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                  ),
                ]),
                const SizedBox(height: 14),
                Row(children: [
                  Icon(Icons.schedule_rounded, size: 17, color: kMuted),
                  const SizedBox(width: 6),
                  Text(
                    '${_dateLabel(p.start, ar: s.ar)} · ${_hm(p.start)} – ${_hm(p.end)} · ${s.ar ? '$mins دقيقة' : '$mins min'}',
                    style: TextStyle(color: kMuted, fontSize: 13),
                  ),
                ]),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 140),
                  child: SingleChildScrollView(
                    child: Text(
                      (p.description == null || p.description!.isEmpty)
                          ? (s.ar ? 'مفيش وصف للبرنامج ده من المزوّد.' : 'No description from the provider.')
                          : p.description!,
                      style: const TextStyle(fontSize: 14, height: 1.55),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(children: [
                  if (future) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          _toggleReminder(ch, p);
                          setSheetState(() {});
                        },
                        icon: Icon(reminded ? Icons.notifications_active_rounded : Icons.notifications_none_rounded),
                        label: Text(reminded
                            ? (s.ar ? 'التذكير شغال' : 'Reminder on')
                            : (s.ar ? 'فكّرني' : 'Remind me')),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.of(sheetContext).pop();
                        _play(ch);
                      },
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: Text(s.ar ? 'شاهد القناة' : 'Watch channel'),
                    ),
                  ),
                ]),
                if (future)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      s.ar
                          ? 'هنبعتلك إشعار قبل ما يبدأ، طول ما سهرة شغالة.'
                          : "We'll notify you before it starts, while Sahra is running.",
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
              ]),
            ),
          );
        },
      ),
    );
  }

  String _startsIn(DateTime start, DateTime now, {required bool ar}) {
    final d = start.difference(now);
    if (d.inMinutes < 60) return ar ? 'بعد ${d.inMinutes} دقيقة' : 'in ${d.inMinutes} min';
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (ar) return m == 0 ? 'بعد $h ساعة' : 'بعد $h ساعة و$m دقيقة';
    return m == 0 ? 'in ${h}h' : 'in ${h}h ${m}m';
  }

  String _dateLabel(DateTime t, {required bool ar}) {
    const arDays = ['الاتنين', 'التلات', 'الأربع', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
    const enDays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final day = (ar ? arDays : enDays)[t.weekday - 1];
    return '$day ${t.day}/${t.month}';
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _minuteTicker.dispose();
    _filterLoadTimer?.cancel();
    _filterController.dispose();
    _hoverTimer?.cancel();
    _previewKeepAlive?.cancel();
    _preview.dispose();
    _previewChannel.dispose();
    _hBucket.dispose();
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
            tooltip: s.ar ? 'حدّث الدليل' : 'Refresh guide',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading
                ? null
                : () {
                    setState(() => _loading = true);
                    _load(force: true);
                  },
          ),
          IconButton(
            tooltip: s.ar ? 'دلوقتي' : 'Now',
            icon: const Icon(Icons.schedule_rounded),
            onPressed: _goNow,
          ),
        ],
      ),
      body: Column(children: [
        _toolbar(s, compact),
        if (_emptyEpg) _emptyBanner(s, compact),
        if (_channels.isEmpty && _filter.trim().isNotEmpty)
          Expanded(
            child: EmptyState(
              icon: Icons.search_off_rounded,
              title: s.noResults,
              message: s.ar
                  ? 'مفيش قناة بالاسم ده في الدليل ده.'
                  : 'No channel with that name in this guide.',
              action: OutlinedButton.icon(
                onPressed: _clearFilter,
                icon: const Icon(Icons.close_rounded, size: 18),
                label: Text(s.ar ? 'امسح البحث' : 'Clear search'),
              ),
            ),
          )
        else
        Expanded(child: Stack(children: [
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
              child: LayoutBuilder(builder: (context, constraints) {
                final viewportW = constraints.maxWidth;
                return SingleChildScrollView(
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
                        // Rebuilds only when the horizontal bucket changes;
                        // each row then builds just the cells intersecting
                        // the viewport slice (plus a bucket of margin).
                        child: ValueListenableBuilder<int>(
                          valueListenable: _hBucket,
                          builder: (context, bucket, _) {
                            final viewLeft = bucket * _bucketPx - _bucketPx;
                            final viewRight = bucket * _bucketPx + _bucketPx + viewportW + _bucketPx;
                            return ListView.builder(
                              controller: _vRight,
                              itemExtent: _rowH,
                              itemCount: _channels.length,
                              itemBuilder: (c, i) => MouseRegion(
                                onEnter: (_) => _hover(_channels[i]),
                                onExit: (_) => _hover(null),
                                child: _ProgramRow(
                                  channel: _channels[i],
                                  programs: _programs[_channels[i].id] ?? const [],
                                  x: _x,
                                  from: _from,
                                  to: _to,
                                  now: now,
                                  viewLeft: viewLeft,
                                  viewRight: viewRight,
                                  reminderKeys: _reminderKeys,
                                  onTapProgram: (p) => _tapProgram(_channels[i], p),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ]),
                    // now line, with the time in a pill on the ruler
                    if (_dayOffset == 0) Positioned(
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
                    if (_dayOffset == 0) Positioned(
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
                );
              }),
            ),
          ],
        ),
      )),
        PositionedDirectional(
          end: 20,
          bottom: 20,
          // Only this tile rebuilds when the hover preview starts/stops.
          child: ValueListenableBuilder<MediaItem?>(
            valueListenable: _previewChannel,
            builder: (context, previewChannel, _) => AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              child: previewChannel == null
                  ? const SizedBox.shrink()
                  : _PreviewTile(
                      key: ValueKey(previewChannel.id),
                      channel: previewChannel,
                      preview: _preview,
                      now: app.epg.forChannel(previewChannel.id, now, now.add(const Duration(minutes: 1))),
                      onEnter: () => _hoverTimer?.cancel(),
                      onExit: () => _hover(null),
                      onTap: () => _play(previewChannel),
                    ),
            ),
          ),
        ),
        ])),
      ]),
    );
  }

  Widget _toolbar(S s, bool compact) {
    final dayChips = <Widget>[
      ChoiceChip(
        label: Text(s.ar ? 'النهاردة' : 'Today'),
        selected: _dayOffset == 0,
        onSelected: (_) => _setDay(0),
      ),
      const SizedBox(width: 8),
      ChoiceChip(
        label: Text(s.ar ? 'بكرة' : 'Tomorrow'),
        selected: _dayOffset == 1,
        onSelected: (_) => _setDay(1),
      ),
    ];
    final date = Text(_dateLabel(_from, ar: s.ar),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: kMuted, fontWeight: FontWeight.w600));
    final filter = TextField(
      controller: _filterController,
      onChanged: _setFilter,
      decoration: InputDecoration(
        isDense: true,
        hintText: s.ar ? 'دوّر على قناة…' : 'Find a channel…',
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
      ),
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(compact ? 12 : 20, 4, compact ? 12 : 20, 10),
      // Phone width can't fit chips + date + a usable filter on one row
      // (it overflowed by 38-59px at 390): stack the filter full-width
      // under the day nav instead of squeezing any of them.
      child: compact
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                ...dayChips,
                const SizedBox(width: 12),
                Expanded(child: date),
              ]),
              const SizedBox(height: 8),
              filter,
            ])
          : Row(children: [
              ...dayChips,
              const SizedBox(width: 12),
              date,
              const Spacer(),
              SizedBox(width: 240, child: filter),
            ]),
    );
  }

  Widget _emptyBanner(S s, bool compact) {
    final updated = app.epg.lastFetched(_channels.map((c) => c.id).toList());
    final message = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        s.ar ? 'مفيش بيانات دليل للقنوات دي في الفترة دي' : 'No guide data for these channels in this window',
        style: const TextStyle(fontWeight: FontWeight.w700),
      ),
      const SizedBox(height: 2),
      Text(
        [
          s.ar
              ? 'المزوّد ممكن ما يكونش بيبعت EPG للقنوات دي، أو لسه بيتحمّل.'
              : 'Your provider may not send EPG for these channels, or it is still loading.',
          if (updated != null)
            s.ar ? 'آخر تحديث ${_hm(updated)}' : 'Last updated ${_hm(updated)}',
        ].join(' · '),
        style: TextStyle(color: kMuted, fontSize: 12.5),
      ),
    ]);
    final refresh = OutlinedButton.icon(
      onPressed: _loading
          ? null
          : () {
              setState(() => _loading = true);
              _load(force: true);
            },
      icon: const Icon(Icons.refresh_rounded, size: 18),
      label: Text(s.ar ? 'حدّث الدليل' : 'Refresh guide'),
    );
    return Container(
      margin: EdgeInsets.fromLTRB(compact ? 12 : 20, 0, compact ? 12 : 20, 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: kSurface,
        borderRadius: BorderRadius.circular(Radii.m),
        border: Border.all(color: kStroke),
      ),
      // On phone widths the refresh button gets its own row rather than
      // squeezing the message into a sliver beside it.
      child: compact
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Icon(Icons.event_busy_rounded, color: kMuted),
                const SizedBox(width: 12),
                Expanded(child: message),
              ]),
              const SizedBox(height: 10),
              refresh,
            ])
          : Row(children: [
              Icon(Icons.event_busy_rounded, color: kMuted),
              const SizedBox(width: 12),
              Expanded(child: message),
              const SizedBox(width: 12),
              refresh,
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

  /// Horizontal slice (timeline px) worth building cells for: the
  /// viewport plus margin, bucketed by the parent.
  final double viewLeft;
  final double viewRight;
  final Set<String> reminderKeys;
  final void Function(EpgProgram) onTapProgram;

  const _ProgramRow({
    required this.channel,
    required this.programs,
    required this.x,
    required this.from,
    required this.to,
    required this.now,
    required this.viewLeft,
    required this.viewRight,
    required this.reminderKeys,
    required this.onTapProgram,
  });

  String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (programs.isEmpty) {
      // Quiet row: the single empty-state banner explains it once.
      return Container(
        decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kStroke))),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 12),
        child: Text('—', style: TextStyle(color: kMuted.withValues(alpha: 0.5), fontSize: 12)),
      );
    }
    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: kStroke))),
      child: Stack(children: [
        for (final p in programs)
          // Windowed: skip cells entirely outside the viewport slice.
          if (x(p.end.isAfter(to) ? to : p.end) > viewLeft &&
              x(p.start.isBefore(from) ? from : p.start) < viewRight)
          Positioned(
            left: x(p.start.isBefore(from) ? from : p.start),
            width: (x(p.end.isAfter(to) ? to : p.end) - x(p.start.isBefore(from) ? from : p.start)).clamp(2, 100000).toDouble(),
            top: 4,
            bottom: 4,
            child: Tooltip(
              message: p.description ?? p.title,
              waitDuration: const Duration(milliseconds: 600),
              child: InkWell(
                onTap: () => onTapProgram(p),
                borderRadius: BorderRadius.circular(8),
                child: _ProgramCell(
                  program: p,
                  now: now,
                  hm: _hm,
                  reminded: reminderKeys.contains(_GuideScreenState.reminderKey(channel.id, p)),
                ),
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
  final bool reminded;
  const _ProgramCell({required this.program, required this.now, required this.hm, this.reminded = false});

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
          // Past programmes dim via text alpha instead of an Opacity
          // save-layer per cell; alpha-blended text over the cell
          // background composites identically to 0.5 opacity.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(children: [
                if (reminded) ...[
                  Icon(Icons.notifications_active_rounded, size: 14, color: kAccent),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: BidiText(p.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: live ? FontWeight.w700 : FontWeight.w600,
                          color: past ? kText.withValues(alpha: 0.5) : kText)),
                ),
              ]),
              const SizedBox(height: 2),
              Text('${hm(p.start)} – ${hm(p.end)}',
                  maxLines: 1,
                  style: TextStyle(
                      fontSize: 11.5,
                      color: live ? kAccent : (past ? kMuted.withValues(alpha: 0.5) : kMuted))),
            ],
          ),
        ),
      ]),
    );
  }
}
