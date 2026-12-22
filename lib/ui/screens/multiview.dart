import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/live_reconnect.dart';
import '../../core/multiview_layout.dart';
import '../../core/multiview_texture.dart';
import '../../core/normalize.dart';
import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../platform/mac_bridge.dart';
import '../../state/app_state.dart';
import '../launcher.dart';
import '../widgets/cached_image.dart';
import '../widgets/reconnect_chip.dart';
import '../widgets/mac_icons.dart';

/// Tile arrangements, UHF-style. Names match SavedMultiview.layout strings.
enum _Layout {
  grid('grid'),
  mainSide('main_side'),
  columns('columns'),
  focusStrip('focus_strip');

  final String id;
  const _Layout(this.id);

  static _Layout fromId(String? id) =>
      values.firstWhere((l) => l.id == normalizeMultiviewLayout(id));

  String label(bool ar) => switch (this) {
        _Layout.grid => ar ? 'شبكة' : 'Grid',
        _Layout.mainSide => ar ? 'رئيسية + جنب' : 'Main + side',
        _Layout.columns => ar ? 'أعمدة جنب بعض' : 'Columns',
        _Layout.focusStrip => ar ? 'كبيرة + شريط تحت' : 'Focus + strip',
      };

  IconData get icon => switch (this) {
        _Layout.grid => Icons.grid_view_rounded,
        _Layout.mainSide => Icons.view_sidebar_rounded,
        _Layout.columns => Icons.view_column_rounded,
        _Layout.focusStrip => Icons.view_agenda_rounded,
      };
}

/// Watch up to 4 live channels at once. Only the focused tile plays sound.
class MultiviewScreen extends StatefulWidget {
  final List<MediaItem> initial;
  final List<MediaItem> pool;
  final String? initialLayout;
  const MultiviewScreen({super.key, required this.initial, required this.pool, this.initialLayout});

  @override
  State<MultiviewScreen> createState() => _MultiviewScreenState();
}

class _Slot {
  // Stable identity so swapping tiles moves the existing Video element (and
  // its texture) instead of recreating it: streams never reopen on a swap.
  final Key key = UniqueKey();
  final Player player;
  final VideoController controller;
  // Texture bucket currently applied to the controller (null = uncapped),
  // plus a sequence guard so rapid layout toggles can't land out of order.
  (int, int)? textureBucket;
  int textureSeq = 0;
  MediaItem? channel;
  // mpv tuning; the first open waits for it, like the main player.
  Future<void> configured = Future.value();
  // Auto-reconnect state for this tile.
  final LiveReconnectPolicy policy = LiveReconnectPolicy();
  final List<StreamSubscription<dynamic>> subs = [];
  Timer? retry;
  _Slot(this.player, this.controller);

  void cancel() {
    retry?.cancel();
    for (final s in subs) {
      s.cancel();
    }
  }
}

class _MultiviewScreenState extends State<MultiviewScreen> {
  final app = AppState.instance;
  static const _max = multiviewMaxTiles;
  final List<_Slot> _slots = [];
  int _focus = 0;
  bool _fullscreen = false;
  // True while a tile is expanded into the full player on top of us:
  // tiles pause instead of decoding behind it.
  bool _covered = false;
  Timer? _watchdog;
  late _Layout _layout = _Layout.fromId(widget.initialLayout);
  // Tile chrome fades out after a few idle seconds, like a TV player.
  bool _chrome = true;
  Timer? _chromeTimer;
  double _volume = 100;
  bool _muted = false;
  bool _overLimitConfirmed = false;
  // Now-playing programme per channel id, refreshed on a minute timer
  // (never queried in build).
  Map<int, String> _nowTitles = const {};
  Timer? _epgTimer;
  List<MediaItem> _favPicks = const [];

  @override
  void initState() {
    super.initState();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) => _checkStalls());
    // Defer catalog refresh while tiles are playing, like the main player.
    app.playbackStarted();
    MacBridge.keepAwake(this, true); // macOS: no display sleep while watching
    for (final ch in widget.initial.take(_max)) {
      _addSlot(ch);
    }
    if (_slots.isEmpty) _addSlot(null);
    _syncTextureSizes();
    _applyAudio();
    _favPicks = app.catalog.favorites().where((m) => m.kind == MediaKind.live).take(4).toList();
    _refreshEpg();
    _epgTimer = Timer.periodic(const Duration(seconds: 60), (_) => _refreshEpg());
    _pokeChrome();
    // Opening a saved set already over the limit: warn once, don't block.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final playing = _slots.where((s) => s.channel != null).length;
      if (playing > 1 && !_overLimitConfirmed) {
        final max = await app.maxConnections();
        if (mounted && playing > max) {
          _overLimitConfirmed = true;
          final s = S.of(context);
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
            content: Text(s.ar
                ? 'فاتح $playing شاشات واشتراكك يسمح بـ $max اتصال — المزود ممكن يرفض أو يقطع واحدة.'
                : '$playing screens open, subscription allows $max connection(s) — the provider may refuse or kick one.'),
          ));
        }
      }
    });
  }

  void _refreshEpg() {
    final now = DateTime.now();
    final titles = <int, String>{};
    for (final slot in _slots) {
      final ch = slot.channel;
      if (ch == null || titles.containsKey(ch.id)) continue;
      try {
        final list = app.epg.forChannel(ch.id, now, now.add(const Duration(minutes: 1)));
        if (list.isNotEmpty) titles[ch.id] = list.first.title;
      } catch (_) {}
    }
    if (mounted) setState(() => _nowTitles = titles);
  }

  void _pokeChrome() {
    _chromeTimer?.cancel();
    if (!_chrome && mounted) setState(() => _chrome = true);
    _chromeTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && !_covered) setState(() => _chrome = false);
    });
  }

  /// Moves audio focus to tile [i]: exactly one tile is audible.
  void _setFocus(int i) {
    if (i < 0 || i >= _slots.length) return;
    setState(() => _focus = i);
    _syncTextureSizes(); // focus_strip geometry/buckets follow focus
    _applyAudio();
    _pokeChrome();
  }

  /// Connection guard: adding a tile past the account's known
  /// max_connections can make the provider refuse or kick a stream, so
  /// the user confirms once per session before we exceed it.
  Future<bool> _guardAdd() async {
    if (_overLimitConfirmed) return true;
    final max = await app.maxConnections();
    if (!multiviewNeedsConfirm(_slots.where((s) => s.channel != null).length, max)) return true;
    if (!mounted) return false;
    final s = S.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.ar ? 'عدّيت حد الاتصالات' : 'Over the connection limit'),
        content: Text(s.ar
            ? 'اشتراكك يسمح بـ $max اتصال في نفس الوقت. شاشة إضافية ممكن المزود يرفضها أو يقطع واحدة شغالة. تكمل؟'
            : 'Your subscription allows $max simultaneous connection(s). An extra screen may be refused by the provider, or kick a playing one. Continue?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(s.ar ? 'كمّل' : 'Continue')),
        ],
      ),
    );
    if (ok == true) _overLimitConfirmed = true;
    return ok == true;
  }

  /// Swaps two tiles by moving their slots: the keyed Video elements move
  /// with them, so neither stream reopens.
  void _swap(int a, int b) {
    if (a == b || a >= _slots.length || b >= _slots.length) return;
    setState(() {
      final tmp = _slots[a];
      _slots[a] = _slots[b];
      _slots[b] = tmp;
      if (_focus == a) {
        _focus = b;
      } else if (_focus == b) {
        _focus = a;
      }
    });
    // A swap can move a tile into/out of the hero role: re-bucket.
    _syncTextureSizes();
    _applyAudio();
    _pokeChrome();
  }

  /// Caps each tile's video texture at its layout bucket. Uses
  /// [VideoController.setSize] on the existing controller, so changing
  /// layout/count/role never recreates a controller or reopens a stream;
  /// tiles whose bucket is unchanged are untouched.
  void _syncTextureSizes() {
    for (var i = 0; i < _slots.length; i++) {
      final slot = _slots[i];
      final bucket = multiviewTextureBucket(_layout.id, _slots.length, i, focus: _focus);
      if (bucket == slot.textureBucket) continue;
      final seq = ++slot.textureSeq;
      unawaited(() async {
        try {
          await slot.controller.setSize(width: bucket?.$1, height: bucket?.$2);
          // Only record success, and only if no newer bucket superseded
          // this one while the platform call was in flight.
          if (seq == slot.textureSeq) slot.textureBucket = bucket;
        } catch (_) {
          // Leave the old bucket recorded so the next sync retries.
        }
      }());
    }
  }

  _Slot _addSlot(MediaItem? ch) {
    final p = Player(configuration: PlayerConfiguration(bufferSize: 12 * 1024 * 1024));
    // Start at the bucket for the position this tile will occupy, so the
    // first frame is already capped; _syncTextureSizes corrects the
    // existing tiles (and this one, if more follow) afterwards.
    final bucket = multiviewTextureBucket(_layout.id, _slots.length + 1, _slots.length);
    final slot = _Slot(
      p,
      VideoController(
        p,
        configuration: VideoControllerConfiguration(width: bucket?.$1, height: bucket?.$2),
      ),
    )..textureBucket = bucket;
    _slots.add(slot);
    slot.subs
      ..add(p.stream.error.listen((e) {
        if (e.isNotEmpty) _slotFailure(slot);
      }))
      ..add(p.stream.completed.listen((done) {
        if (done) _slotFailure(slot);
      }))
      ..add(p.stream.position.listen((pos) {
        final was = slot.policy.recovering;
        slot.policy.onPosition(pos, DateTime.now());
        if (was != slot.policy.recovering && mounted) setState(() {});
      }));
    slot.configured = _configure(p);
    if (ch != null) _play(slot, ch);
    return slot;
  }

  Future<void> _configure(Player p) async {
    // A tile is a quarter of the window at most, and there can be four of
    // them: cap each one's cache well below the main player's, so four
    // live streams don't buffer like four full-screen players.
    final caps = multiviewBufferCaps(_slots.length);
    final props = {
      'cache': 'yes',
      'cache-secs': '${caps.cacheSecs}',
      'demuxer-max-bytes': '${caps.demuxerMiB}MiB',
      'demuxer-max-back-bytes': '${caps.backMiB}MiB',
      'demuxer-readahead-secs': '5',
      'network-timeout': '20',
      'hwdec': 'auto-safe',
      // No lavf-level reconnect: LiveReconnectPolicy owns recovery (same
      // as the main player's live profile). Two layers reopening at once
      // can double-open and burn provider connection slots.
      'stream-lavf-o': 'reconnect=0,reconnect_streamed=0,reconnect_on_network_error=0',
    };
    try {
      final dynamic native = p.platform;
      for (final e in props.entries) {
        try {
          await native.setProperty(e.key, e.value);
        } catch (_) {}
      }
    } catch (_) {}
  }

  void _play(_Slot slot, MediaItem ch) {
    slot.channel = ch;
    _refreshEpg();
    slot.retry?.cancel();
    slot.policy.start(DateTime.now());
    app.prefs.addRecentLive(ch.id);
    unawaited(() async {
      // Tuning first, then open, like the main player: opening first would
      // buffer at mpv defaults until the properties land.
      await slot.configured;
      if (!mounted || slot.channel != ch || !_slots.contains(slot)) return;
      try {
        await slot.player.open(Media(app.api.liveUrl(ch.id)));
      } catch (_) {}
      // Track selection is per file, so re-apply it once the file is open.
      if (mounted && slot.channel == ch) _applyAudio();
    }());
  }

  /// A tile's stream dropped, ended or stalled: reopen it with backoff.
  void _slotFailure(_Slot slot) {
    // While covered the tiles are paused on purpose; the stall watchdog
    // re-checks them after resume instead of reconnecting behind the player.
    if (!mounted || _covered || slot.channel == null || !_slots.contains(slot)) return;
    final delay = slot.policy.onFailure(DateTime.now());
    if (delay == null) return;
    slot.retry?.cancel();
    slot.retry = Timer(delay, () => _reopen(slot));
    setState(() {});
  }

  void _reopen(_Slot slot) {
    slot.retry?.cancel();
    final ch = slot.channel;
    if (!mounted || _covered || ch == null || !_slots.contains(slot)) return;
    unawaited(() async {
      try {
        await slot.player.open(Media(app.api.liveUrl(ch.id)));
      } catch (_) {}
      // Report the reopen only once open() returns, like the main player:
      // until then the policy stays "waiting", so the watchdog and
      // duplicate error signals can't start a second attempt. The stall
      // clock then anchors to the first position advance, not this moment.
      if (mounted && slot.channel == ch && _slots.contains(slot)) {
        slot.policy.onReopened(DateTime.now());
        _applyAudio();
        setState(() {});
      }
    }());
    setState(() {});
  }

  void _checkStalls() {
    final now = DateTime.now();
    for (final slot in List.of(_slots)) {
      if (slot.channel != null && slot.policy.isStalled(now, wantsPlayback: !_covered)) _slotFailure(slot);
    }
  }

  /// Only the focused tile makes sound. The others don't just mute: with
  /// no audio or subtitle track selected, mpv doesn't decode them at all.
  void _applyAudio() {
    for (var i = 0; i < _slots.length; i++) {
      final focused = i == _focus;
      final p = _slots[i].player;
      unawaited(() async {
        try {
          await p.setVolume(focused && !_muted ? _volume : 0);
        } catch (_) {}
        try {
          final dynamic native = p.platform;
          await native.setProperty('aid', focused ? 'auto' : 'no');
          await native.setProperty('sid', focused ? 'auto' : 'no');
        } catch (_) {}
      }());
    }
  }

  /// Expands a tile into the full player. Tiles pause while it is on top
  /// instead of decoding (and holding provider connections at full rate)
  /// behind it, and resume when it closes.
  Future<void> _expand(_Slot slot) async {
    final ch = slot.channel;
    if (ch == null || _covered) return;
    _covered = true;
    for (final s in _slots) {
      s.retry?.cancel();
      unawaited(() async {
        try {
          await s.player.pause();
        } catch (_) {}
      }());
    }
    try {
      await playLive(context, ch, list: widget.pool);
    } finally {
      _covered = false;
      if (mounted) {
        for (final s in _slots) {
          if (s.channel == null) continue;
          // Restart the stall clock: paused time is not a stall.
          s.policy.resumed(DateTime.now());
          if (s.policy.waiting) {
            // A reconnect was pending when we covered; run it now.
            _reopen(s);
          } else {
            unawaited(() async {
              try {
                await s.player.play();
              } catch (_) {}
            }());
          }
        }
        _applyAudio();
      }
    }
  }

  void _remove(int i) {
    if (i < 0 || i >= _slots.length) return;
    final s = _slots.removeAt(i);
    s.cancel();
    s.player.dispose();
    // Focus follows its tile: removing a tile before the focused one
    // shifts the index down instead of handing audio to the next tile.
    _focus = multiviewFocusAfterRemove(_focus, i, _slots.length);
    if (_slots.isEmpty) _addSlot(null);
    // Remaining tiles grow into the freed space: raise their buckets.
    _syncTextureSizes();
    _applyAudio();
    setState(() {});
  }

  /// Saves this layout so it can be reopened from Home (UHF-style).
  Future<void> _save() async {
    final s = S.of(context);
    final channels = [for (final x in _slots) if (x.channel case final c?) c];
    if (channels.isEmpty) return;
    final ctrl = TextEditingController(text: channels.map((c) => c.title).take(2).join(' + '));
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.ar ? 'احفظ المشاهدة المتعددة' : 'Save this multiview'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: InputDecoration(labelText: s.ar ? 'الاسم' : 'Name'),
          onSubmitted: (v) => Navigator.pop(c, v),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(s.ar ? 'إلغاء' : 'Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, ctrl.text), child: Text(s.ar ? 'احفظ' : 'Save')),
        ],
      ),
    );
    // Not disposed here: the dialog's field still uses it while closing.
    if (name == null || !mounted) return;
    app.prefs.saveMultiview(name, [for (final c in channels) c.id], layout: _layout.id);
    app.layoutTick.value++;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
      content: Text(s.ar ? 'اتحفظت، هتلاقيها في الرئيسية.' : 'Saved. You can reopen it from Home.'),
    ));
  }

  /// Picks a channel for tile [index], or — when [index] is null, the
  /// app-bar "Add channel" — for the first empty tile, growing the grid
  /// only when no tile is empty. Filling an empty tile starts a new
  /// stream just like adding one, so both go through the connection
  /// guard; swapping the channel on a playing tile does not.
  Future<void> _pick(int? index) async {
    if (index != null && (index < 0 || index >= _slots.length)) return;
    final target = index ??
        multiviewFirstEmpty([for (final s in _slots) s.channel != null]);
    if (target == null && _slots.length >= _max) return;
    final fillsEmpty = target == null || _slots[target].channel == null;
    if (fillsEmpty && !await _guardAdd()) return;
    if (!mounted) return;
    final ch = await showDialog<MediaItem>(
      context: context,
      builder: (_) => _ChannelPicker(pool: widget.pool),
    );
    if (ch == null || !mounted) return;
    setState(() {
      if (target == null) {
        if (_slots.length < _max) {
          _addSlot(ch);
          _focus = _slots.length - 1;
          // Existing tiles shrink to make room: lower their buckets.
          _syncTextureSizes();
        }
      } else if (target < _slots.length) {
        _play(_slots[target], ch);
        _focus = target;
      }
      _applyAudio();
    });
  }

  Future<void> _toggleFullscreen() async {
    if (!(Platform.isWindows || Platform.isMacOS)) return;
    _fullscreen = !_fullscreen;
    try {
      await windowManager.setFullScreen(_fullscreen);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (_fullscreen) {
      try {
        windowManager.setFullScreen(false);
      } catch (_) {}
    }
    _watchdog?.cancel();
    _chromeTimer?.cancel();
    _epgTimer?.cancel();
    app.playbackFinished();
    MacBridge.keepAwake(this, false);
    for (final s in _slots) {
      s.cancel();
      s.player.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final n = _slots.length;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF): () {
          if (_focus < _slots.length) _expand(_slots[_focus]);
        },
        const SingleActivator(LogicalKeyboardKey.keyM): () {
          setState(() => _muted = !_muted);
          _applyAudio();
          _pokeChrome();
        },
        const SingleActivator(LogicalKeyboardKey.keyL): () {
          setState(() => _layout = _Layout.values[(_layout.index + 1) % _Layout.values.length]);
          _syncTextureSizes();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) {
            _toggleFullscreen();
          } else {
            Navigator.of(context).maybePop();
          }
        },
        for (var i = 0; i < 4; i++)
          SingleActivator(LogicalKeyboardKey(0x00000000031 + i)): () => _setFocus(i),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: _fullscreen
              ? null
              : AppBar(
                  backgroundColor: mediaPalette.surface,
                  title: Text(s.ar ? 'مشاهدة متعددة' : 'Multiview',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  actions: [
                    _layoutMenu(s),
                    if (n < _max || _slots.any((x) => x.channel == null))
                      TextButton.icon(
                        onPressed: () => _pick(null),
                        icon: const Icon(Icons.add_rounded),
                        label: Text(s.ar ? 'ضيف قناة' : 'Add channel'),
                      ),
                    if (_slots.any((x) => x.channel != null))
                      TextButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.bookmark_add_outlined),
                        label: Text(s.ar ? 'احفظ' : 'Save'),
                      ),
                    IconButton(
                      tooltip: 'F',
                      onPressed: _toggleFullscreen,
                      icon: const Icon(Icons.fullscreen_rounded),
                    ),
                  ],
                ),
          body: MouseRegion(
            onHover: (_) => _pokeChrome(),
            child: LayoutBuilder(builder: (context, c) {
              final rects = _rects(Size(c.maxWidth, c.maxHeight), n);
              return Stack(children: [
                for (var i = 0; i < n; i++)
                  Positioned.fromRect(
                    key: _slots[i].key,
                    rect: rects[i],
                    child: _tile(context, i),
                  ),
                // Fullscreen hides the app bar; keep layout + exit reachable
                // while tile chrome is up.
                if (_fullscreen)
                  Positioned(
                    top: 8,
                    right: 8,
                    child: _chromeWrap(Row(mainAxisSize: MainAxisSize.min, children: [
                      _layoutMenu(s, dark: true),
                      _iconBtn(Icons.fullscreen_exit_rounded, _toggleFullscreen),
                    ])),
                  ),
              ]);
            }),
          ),
        ),
      ),
    );
  }


  /// Tile rectangles for the current layout preset (pure geometry in
  /// multiview_layout.dart, unit-tested).
  List<Rect> _rects(Size size, int n) => [
        for (final r in multiviewRects(_layout.id, n, size.width, size.height, focus: _focus))
          Rect.fromLTWH(r.$1, r.$2, r.$3, r.$4),
      ];

  Widget _layoutMenu(S s, {bool dark = false}) => PopupMenuButton<_Layout>(
        tooltip: s.ar ? 'ترتيب الشاشات' : 'Layout',
        initialValue: _layout,
        onSelected: (l) {
          setState(() => _layout = l);
          _syncTextureSizes();
        },
        itemBuilder: (_) => [
          for (final l in _Layout.values)
            PopupMenuItem(
              value: l,
              child: Row(children: [
                Icon(l.icon, size: 18, color: l == _layout ? kAccent : null),
                const SizedBox(width: 10),
                Text(l.label(s.ar)),
                if (l == _layout) ...[const Spacer(), Icon(Icons.check_rounded, size: 16, color: kAccent)],
              ]),
            ),
        ],
        icon: Icon(macIcon(_layout.icon), color: dark ? kOnMedia : null),
        style: dark ? IconButton.styleFrom(backgroundColor: const Color(0x99000000)) : null,
      );

  /// Fades tile chrome out when idle; hidden chrome takes no taps.
  Widget _chromeWrap(Widget child) => IgnorePointer(
        ignoring: !_chrome,
        child: AnimatedOpacity(
          opacity: _chrome ? 1 : 0,
          duration: const Duration(milliseconds: 250),
          child: child,
        ),
      );

  Widget _tile(BuildContext context, int i) {
    final s = S.of(context);
    final slot = _slots[i];
    final focused = i == _focus;
    final ch = slot.channel;
    final tile = GestureDetector(
      onTap: () => _setFocus(i),
      onDoubleTap: ch == null ? null : () => _expand(slot),
      child: Container(
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          border: Border.all(color: focused ? kAccent : Colors.transparent, width: 2),
        ),
        child: Stack(fit: StackFit.expand, children: [
          if (ch == null)
            _emptyTile(s, i)
          else
            Video(controller: slot.controller, controls: NoVideoControls, fill: Colors.black),
          if (ch != null && slot.policy.recovering)
            Align(
              alignment: const Alignment(0, 0.7),
              child: ReconnectChip(
                attempt: slot.policy.attempts,
                ar: s.ar,
                onRetry: slot.policy.showManualRetry ? () => _reopen(slot) : null,
              ),
            ),
          if (ch != null)
            Positioned(
              left: 8,
              top: 8,
              right: 8,
              child: _chromeWrap(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(8)),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      GestureDetector(
                        onTap: () {
                          if (focused) {
                            setState(() => _muted = !_muted);
                            _applyAudio();
                          } else {
                            _setFocus(i);
                          }
                        },
                        child: Icon(
                            focused && !_muted ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                            size: 18,
                            color: focused && !_muted ? kAccent : kOnMedia),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                          Text(ch.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: kOnMedia, fontSize: 12.5, fontWeight: FontWeight.w700)),
                          if (_nowTitles[ch.id] case final now?)
                            Text(now,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Color(0xB3FFFFFF), fontSize: 11)),
                        ]),
                      ),
                    ]),
                  ),
                ),
                const Spacer(),
                _iconBtn(Icons.swap_horiz_rounded, () => _pick(i)),
                _iconBtn(Icons.open_in_full_rounded, () => _expand(slot)),
                _iconBtn(Icons.close_rounded, () => _remove(i)),
              ])),
            ),
          // Focused tile volume, while chrome is up.
          if (ch != null && focused)
            Positioned(
              left: 8,
              bottom: 8,
              child: _chromeWrap(Container(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(color: const Color(0x99000000), borderRadius: BorderRadius.circular(20)),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(_muted || _volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, size: 16, color: kOnMedia),
                  SizedBox(
                    width: 110,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                        overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                      ),
                      child: Slider(
                        value: _volume,
                        min: 0,
                        max: 100,
                        activeColor: kAccent,
                        inactiveColor: const Color(0x55FFFFFF),
                        onChanged: (v) {
                          setState(() { _volume = v; _muted = false; });
                          _pokeChrome();
                          unawaited(() async {
                            try {
                              await slot.player.setVolume(v);
                            } catch (_) {}
                          }());
                        },
                      ),
                    ),
                  ),
                ]),
              )),
            ),
        ]),
      ),
    );
    // Long-press drag to swap tiles. The feedback is a label card, not the
    // video itself, so no second texture/stream is ever created; on drop
    // the slots (and their keyed Video elements) simply trade places.
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => d.data != i,
      onAcceptWithDetails: (d) => _swap(d.data, i),
      builder: (context, candidates, _) => LongPressDraggable<int>(
        data: i,
        feedback: Material(
          color: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xE61A1A1A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: kAccent, width: 1.5),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.drag_indicator_rounded, size: 16, color: kOnMedia),
              const SizedBox(width: 6),
              Text(ch?.title ?? (s.ar ? 'شاشة فاضية' : 'Empty tile'),
                  style: const TextStyle(color: kOnMedia, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
        childWhenDragging: Opacity(opacity: 0.35, child: tile),
        child: candidates.isEmpty
            ? tile
            : Stack(fit: StackFit.expand, children: [
                tile,
                IgnorePointer(
                  child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(border: Border.all(color: kAccent, width: 3)),
                  ),
                ),
              ]),
      ),
    );
  }

  Widget _emptyTile(S s, int i) {
    return ColoredBox(
      color: const Color(0xFF101010),
      child: Center(
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(macIcon(Icons.grid_view_rounded), size: 40, color: const Color(0x66FFFFFF)),
            const SizedBox(height: 10),
            Text(s.ar ? 'اختار قناة' : 'Pick a channel',
                style: const TextStyle(color: kOnMedia, fontSize: 15, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(s.ar ? 'أو اسحب شاشة هنا للتبديل' : 'Or drag a tile here to swap',
                style: const TextStyle(color: Color(0x99FFFFFF), fontSize: 12)),
            const SizedBox(height: 14),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final fav in _favPicks)
                  ActionChip(
                    avatar: SizedBox(
                      width: 22,
                      height: 22,
                      child: NetImage(fav.image, fit: BoxFit.contain, decodeWidth: 44),
                    ),
                    label: Text(fav.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                    onPressed: () async {
                      if (!await _guardAdd() || !mounted) return;
                      setState(() {
                        _play(_slots[i], fav);
                        _focus = i;
                        _applyAudio();
                      });
                    },
                  ),
                OutlinedButton.icon(
                  onPressed: () => _pick(i),
                  icon: const Icon(Icons.add_rounded),
                  label: Text(s.ar ? 'كل القنوات' : 'All channels'),
                ),
              ],
            ),
          ]),
        ),
      ),
    );
  }

  Widget _iconBtn(IconData icon, VoidCallback f) => IconButton(
        onPressed: f,
        iconSize: 18,
        style: IconButton.styleFrom(backgroundColor: const Color(0x99000000)),
        icon: Icon(macIcon(icon), color: kOnMedia),
      );
}

class _ChannelPicker extends StatefulWidget {
  final List<MediaItem> pool;
  const _ChannelPicker({required this.pool});

  @override
  State<_ChannelPicker> createState() => _ChannelPickerState();
}

class _ChannelPickerState extends State<_ChannelPicker> {
  final app = AppState.instance;
  Timer? _timer;
  String _q = '';
  List<MediaItem> _list = const [];

  @override
  void initState() {
    super.initState();
    _list = _compute('');
  }

  @override
  void didUpdateWidget(covariant _ChannelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pool, widget.pool)) _list = _compute(_q);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _onQuery(String value) {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      setState(() {
        _q = value;
        _list = _compute(value);
      });
    });
  }

  List<MediaItem> _compute(String q) {
    if (q.trim().isEmpty) {
      final recent = app.catalog.byIds(MediaKind.live, app.prefs.recentLive);
      final favs = app.catalog.favorites().where((m) => m.kind == MediaKind.live);
      final seen = <int>{};
      return [
        for (final m in [...favs, ...recent, ...widget.pool])
          if (seen.add(m.id)) m,
      ].take(200).toList();
    }
    final f = normalizeForSearch(q);
    final local = widget.pool.where((m) => m.norm.contains(f));
    final global = app.catalog.search(q, limit: 200, kind: MediaKind.live);
    final seen = <int>{};
    return [for (final m in [...local, ...global]) if (seen.add(m.id)) m];
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final list = _list;
    return Dialog(
      backgroundColor: mediaPalette.surface,
      child: SizedBox(
        width: 520,
        height: 600,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              autofocus: true,
              onChanged: _onQuery,
              decoration: InputDecoration(
                hintText: s.ar ? 'دوّر على قناة…' : 'Search channels…',
                prefixIcon: const Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: list.length,
              itemExtent: 60,
              itemBuilder: (c, i) {
                final m = list[i];
                return ListTile(
                  leading: SizedBox(width: 48, height: 36, child: NetImage(m.image, fit: BoxFit.contain, decodeWidth: 60)),
                  title: Text(m.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => Navigator.of(context).pop(m),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}
