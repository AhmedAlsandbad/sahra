import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/strings.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../data/progress_repo.dart';
import '../../data/trakt.dart';
import '../../state/app_state.dart';
import '../../data/xtream_api.dart';
import '../launcher.dart' show liveRequest;
import '../play_request.dart';

class PlayerScreen extends StatefulWidget {
  final PlayRequest request;
  PlayerScreen({super.key, required this.request});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final AppState app = AppState.instance;
  late final Player player = Player(
    configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
  );
  late final VideoController controller = VideoController(player);

  late PlayRequest current;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _saveTimer;
  late final AppLifecycleListener _lifecycle;

  ScrobbleTarget? _target;
  bool _scrobbling = false;
  bool _markedWatched = false;
  bool _ended = false;
  bool _ready = false;
  bool _closing = false;
  int _session = 0;

  // Skip-intro / up-next overlay state
  int? _introEndMs;
  int _lastPosMs = 0;
  int _naturalTicks = 0;
  bool _showSkip = false;
  bool _showNext = false;

  // Picture / sound controls
  bool _panel = false;
  late double _brightness = double.tryParse(app.db.getKv('player_brightness') ?? '') ?? 0;
  late double _volume = double.tryParse(app.db.getKv('player_volume') ?? '') ?? 100;
  String? _toast;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    current = widget.request;

    _subs.add(player.stream.playing.listen(_onPlaying));
    _subs.add(player.stream.position.listen(_onPosition));
    _subs.add(player.stream.tracks.listen((_) {
      if (mounted && _panel) setState(() {});
    }));
    _subs.add(player.stream.volume.listen((v) {
      _volume = v;
      if (mounted && _panel) setState(() {});
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _subs.add(player.stream.error.listen((err) {
      if (!mounted || err.isEmpty) return;
      if (current.isLive) {
        _reconnectLive();
        return;
      }
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('${S.of(context).playbackError}: $err')),
      );
    }));

    // Periodic checkpoint so at most a few seconds are ever lost.
    _saveTimer = Timer.periodic(Duration(seconds: 10), (_) => _save());

    _lifecycle = AppLifecycleListener(
      onInactive: _save,
      onHide: _save,
      onPause: _save,
      onExitRequested: () async {
        _save();
        _scrobble('stop');
        return AppExitResponse.exit;
      },
    );

    _configured = _configure();
    _open(current);
  }

  // ---------------------------------------------------------------- playback

  late final Future<void> _configured;
  int _reconnects = 0;
  DateTime _lastReconnect = DateTime.fromMillisecondsSinceEpoch(0);
  bool _reconnecting = false;

  /// libmpv tuning for IPTV: big read-ahead buffer, wait for a few seconds
  /// of data before starting, and transparent reconnects on network drops.
  Future<void> _configure() async {
    const props = <String, String>{
      'cache': 'yes',
      'cache-secs': '120',
      'demuxer-max-bytes': '256MiB',
      'demuxer-max-back-bytes': '64MiB',
      'demuxer-readahead-secs': '60',
      'cache-pause-initial': 'yes',
      'cache-pause-wait': '3',
      'network-timeout': '20',
      'stream-lavf-o':
          'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5',
      'hwdec': 'auto-safe',
      // Sharper scaling than mpv's bilinear default.
      'scale': 'spline36',
      'cscale': 'spline36',
      'dscale': 'mitchell',
      'correct-downscaling': 'yes',
      'linear-downscaling': 'yes',
    };
    try {
      await player.setVolume(_volume);
    } catch (_) {}
    try {
      final dynamic native = player.platform;
      await native.setProperty('brightness', '${_brightness.round()}');
      for (final e in props.entries) {
        try {
          await native.setProperty(e.key, e.value);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Live channels: silently reopen the stream when it drops.
  void _reconnectLive() {
    if (_closing || _reconnecting) return;
    final now = DateTime.now();
    if (now.difference(_lastReconnect) > Duration(minutes: 2)) _reconnects = 0;
    if (_reconnects >= 6) return;
    _reconnects++;
    _lastReconnect = now;
    _reconnecting = true;
    if (mounted) setState(() {});
    Future<void>.delayed(Duration(seconds: _reconnects.clamp(1, 5)), () async {
      if (_closing) return;
      try {
        await _open(current);
      } catch (_) {}
      _reconnecting = false;
      if (mounted) setState(() {});
    });
  }

  Future<void> _open(PlayRequest r) async {
    final session = ++_session;
    _target = null;
    _scrobbling = false;
    _markedWatched = false;
    _ended = false;
    _ready = false;
    _naturalTicks = 0;
    _lastPosMs = 0;
    _introEndMs = r.seriesId == null ? null : int.tryParse(app.db.getKv('intro:${r.seriesId}') ?? '');
    if (_showSkip || _showNext) {
      setState(() {
        _showSkip = false;
        _showNext = false;
      });
    }

    await _configured;
    if (session != _session || _closing) return;
    await player.open(Media(r.url), play: r.startMs <= 0);
    if (r.startMs > 0) {
      if (player.state.duration == Duration.zero) {
        await player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(Duration(seconds: 25), onTimeout: () => Duration.zero);
      }
      if (session != _session || _closing) return;
      await player.seek(Duration(milliseconds: r.startMs));
      await player.play();
    }
    _ready = true;
    if (!r.isLive) unawaited(_resolveTrakt(r, session));
    if (r.isLive) unawaited(_loadEpg(r));
  }

  Future<void> _resolveTrakt(PlayRequest r, int session) async {
    if (!app.trakt.connected) return;
    ScrobbleTarget? t;
    if (r.kind == 'movie') {
      t = await app.trakt.movieTarget(vodId: r.id, tmdb: r.tmdb, title: r.title, year: r.year);
    } else if (r.isEpisode && r.seriesId != null && r.season != null && r.episode != null) {
      t = await app.trakt.episodeTarget(
        seriesId: r.seriesId!,
        showTmdb: r.tmdb,
        showTitle: r.title,
        year: r.year,
        season: r.season!,
        number: r.episode!,
      );
    }
    if (session != _session || _closing || t == null) return;
    _target = t;
    if (player.state.playing) _scrobble('start');
  }

  double _percent() {
    final d = player.state.duration.inMilliseconds;
    if (d <= 0) return 0;
    return player.state.position.inMilliseconds / d * 100;
  }

  void _scrobble(String action, {double? progress}) {
    final t = _target;
    if (t == null) return;
    if (action == 'start') {
      _scrobbling = true;
    } else {
      if (!_scrobbling && action == 'pause') return;
      _scrobbling = false;
    }
    unawaited(app.trakt.scrobble(action, t, progress ?? _percent()));
  }

  void _onPlaying(bool playing) {
    if (!_ready) return;
    if (playing) {
      _scrobble('start');
    } else {
      _save();
      _scrobble('pause');
    }
  }

  // ------------------------------------------------------ skip intro / next

  static const _introWindowMs = 6 * 60 * 1000;

  void _onPosition(Duration d) {
    if (!mounted) return;
    final pos = d.inMilliseconds;
    final prev = _lastPosMs;
    _lastPosMs = pos;
    if (!_ready || !current.isEpisode) return;

    final delta = pos - prev;
    if (delta >= 0 && delta < 2000) {
      _naturalTicks++;
    } else if (_naturalTicks > 20 &&
        prev < _introWindowMs &&
        delta >= 15000 &&
        delta <= 200000 &&
        current.seriesId != null) {
      // User manually jumped over the opening: learn it for this show.
      _learnIntro(pos);
      _naturalTicks = 0;
    } else {
      _naturalTicks = 0;
    }

    final dur = player.state.duration.inMilliseconds;
    final intro = _introEndMs;
    final skip = pos > 3000 &&
        (intro != null ? pos < intro - 1500 : pos < 5 * 60 * 1000);
    final next = current.queue.isNotEmpty && dur > 0 && dur - pos <= 45000 && dur - pos > 0;
    if (skip != _showSkip || next != _showNext) {
      setState(() {
        _showSkip = skip;
        _showNext = next;
      });
    }
  }

  void _learnIntro(int endMs) {
    final sid = current.seriesId;
    if (sid == null) return;
    _introEndMs = endMs;
    app.db.setKv('intro:$sid', '$endMs');
  }

  Future<void> _skipIntro() async {
    final pos = player.state.position.inMilliseconds;
    final target = _introEndMs ?? (pos + 85000);
    if (_introEndMs == null) _learnIntro(target);
    _naturalTicks = 0;
    await player.seek(Duration(milliseconds: target));
  }

  // --------------------------------------------------------------- progress

  /// Persists the current position synchronously (SQLite), so closing the
  /// player or the app at any moment keeps your place.
  void _save({bool forceWatched = false}) {
    final r = current;
    if (r.isLive || !_ready) return;
    final pos = player.state.position.inMilliseconds;
    final dur = player.state.duration.inMilliseconds;
    if (dur <= 0 || (pos < 5000 && !forceWatched)) return;

    final watched = forceWatched || pos / dur >= ProgressRepo.watchedThreshold;
    final key = r.isEpisode ? episodeKey(r.id) : movieKey(r.id);
    app.progress.save(ProgressEntry(
      key: key,
      kind: r.isEpisode ? 'episode' : 'movie',
      itemId: r.id,
      seriesId: r.seriesId,
      season: r.season,
      episode: r.episode,
      title: r.title,
      subtitle: r.subtitle,
      image: r.image,
      ext: r.ext,
      positionMs: watched ? dur : pos,
      durationMs: dur,
      watched: watched,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));

    if (watched && !_markedWatched) {
      _markedWatched = true;
      _queueNext();
    }
    app.bumpProgress();
  }

  void _queueNext() {
    final next = current.queue.isEmpty ? null : current.queue.first;
    if (next == null) return;
    app.progress.queue(ProgressEntry(
      key: episodeKey(next.id),
      kind: 'episode',
      itemId: next.id,
      seriesId: next.seriesId,
      season: next.season,
      episode: next.episode,
      title: next.title,
      subtitle: next.subtitle,
      image: next.image,
      ext: next.ext,
      queued: true,
      updatedAt: DateTime.now().millisecondsSinceEpoch + 1,
    ));
  }

  void _onCompleted() {
    if (current.isLive) {
      _reconnectLive();
      return;
    }
    if (_ended) return;
    _ended = true;
    _save(forceWatched: true);
    _scrobble('stop', progress: 100);
    if (current.queue.isNotEmpty) {
      _playNext();
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  void _playNext() {
    if (current.queue.isEmpty) return;
    if (!_ended) {
      _save();
      _scrobble('stop');
    }
    final next = current.queue.first;
    final saved = app.progress.get(episodeKey(next.id));
    final start = (saved != null && !saved.watched && !saved.queued) ? saved.positionMs : 0;
    setState(() {
      current = next.copyWith(startMs: start, queue: current.queue.sublist(1));
    });
    _open(current);
  }

  @override
  void dispose() {
    _closing = true;
    if (_fullscreen) {
      try {
        windowManager.setFullScreen(false);
      } catch (_) {}
    }
    if (_pip) _exitPip();
    _saveTimer?.cancel();
    _toastTimer?.cancel();
    _epgTimer?.cancel();
    _save();
    _scrobble('stop');
    for (final s in _subs) {
      s.cancel();
    }
    _lifecycle.dispose();
    player.dispose();
    super.dispose();
  }

  // ------------------------------------------------------ live: EPG + zapping

  List<EpgEntry> _epg = const [];
  Timer? _epgTimer;

  Future<void> _loadEpg(PlayRequest r) async {
    _epgTimer?.cancel();
    _epg = const [];
    if (!r.isLive) return;
    Future<void> fetch() async {
      try {
        final e = await app.api.shortEpg(r.id);
        if (mounted && current.id == r.id) setState(() => _epg = e);
      } catch (_) {}
    }
    await fetch();
    _epgTimer = Timer.periodic(const Duration(minutes: 5), (_) => fetch());
  }

  String? _epgLine(S s) {
    if (_epg.isEmpty) return null;
    final now = DateTime.now();
    final i = _epg.indexWhere((e) => e.isNow(now));
    String hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    if (i < 0) return '${s.ar ? 'بعده' : 'Next'}: ${_epg.first.title} (${hm(_epg.first.start)})';
    final cur = _epg[i];
    final next = i + 1 < _epg.length ? _epg[i + 1] : null;
    return '${s.ar ? 'الآن' : 'Now'}: ${cur.title} ${hm(cur.start)}–${hm(cur.end)}'
        '${next != null ? '   ·   ${s.ar ? 'بعده' : 'Next'}: ${next.title} ${hm(next.start)}' : ''}';
  }

  /// Channel up / down through the list the channel was opened from.
  void _zap(int delta) {
    final r = current;
    if (!r.isLive || r.channels.length < 2) return;
    final n = r.channels.length;
    final idx = (r.channelIndex + delta) % n;
    final next = liveRequest(r.channels[idx < 0 ? idx + n : idx], list: r.channels);
    setState(() => current = next);
    _flash(next.title);
    _open(next);
  }

  // ------------------------------------------------------------ fullscreen

  bool _fullscreen = false;
  static bool get _desktop => Platform.isWindows || Platform.isMacOS;

  /// Real window fullscreen (the player stays on the same screen, so overlays
  /// like Skip intro / Next episode keep working).
  // ------------------------------------------------------------------- PiP

  bool _pip = false;
  bool _pipHover = false;
  Rect? _savedBounds;

  /// Desktop picture-in-picture: shrink the window into a small always-on-top
  /// player in the corner, so you can keep watching while using other apps.
  Future<void> _togglePip() async {
    if (!_desktop) return;
    try {
      if (!_pip) {
        if (_fullscreen) await _toggleFullscreen(false);
        _savedBounds = await windowManager.getBounds();
        await windowManager.setMinimumSize(const Size(320, 180));
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
        await windowManager.setAlwaysOnTop(true);
        await windowManager.setSize(const Size(512, 288));
        await windowManager.setAlignment(Alignment.bottomRight);
        _pip = true;
        _panel = false;
      } else {
        await _exitPip();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _exitPip() async {
    _pip = false;
    try {
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      await windowManager.setMinimumSize(const Size(900, 600));
      final b = _savedBounds;
      if (b != null) await windowManager.setBounds(b);
    } catch (_) {}
  }

  Widget _pipOverlay() {
    Widget btn(IconData i, VoidCallback f, {double size = 22}) => IconButton(
          onPressed: f,
          iconSize: size,
          style: IconButton.styleFrom(backgroundColor: const Color(0x99000000)),
          icon: Icon(i, color: Colors.white),
        );
    return MouseRegion(
      onEnter: (_) => setState(() => _pipHover = true),
      onExit: (_) => setState(() => _pipHover = false),
      child: AnimatedOpacity(
        opacity: _pipHover ? 1 : 0,
        duration: const Duration(milliseconds: 160),
        child: Stack(children: [
          // Drag the mini window anywhere.
          const Positioned.fill(child: DragToMoveArea(child: SizedBox.expand())),
          Positioned(
            top: 6,
            right: 6,
            child: Row(children: [
              btn(Icons.open_in_full_rounded, _togglePip, size: 18),
              const SizedBox(width: 4),
              btn(Icons.close_rounded, () async {
                await _exitPip();
                if (mounted) Navigator.of(context).maybePop();
              }, size: 18),
            ]),
          ),
          Center(
            child: StreamBuilder<bool>(
              stream: player.stream.playing,
              initialData: player.state.playing,
              builder: (_, snap) => btn(
                (snap.data ?? false) ? Icons.pause_rounded : Icons.play_arrow_rounded,
                () => player.playOrPause(),
                size: 34,
              ),
            ),
          ),
          if (current.isEpisode && current.queue.isNotEmpty)
            Positioned(bottom: 8, right: 8, child: btn(Icons.skip_next_rounded, _playNext)),
          if (current.isLive && current.channels.length > 1) ...[
            Positioned(bottom: 8, left: 8, child: btn(Icons.keyboard_arrow_up_rounded, () => _zap(-1))),
            Positioned(bottom: 8, left: 56, child: btn(Icons.keyboard_arrow_down_rounded, () => _zap(1))),
          ],
        ]),
      ),
    );
  }

  Future<void> _toggleFullscreen([bool? value]) async {
    if (!_desktop) return;
    final next = value ?? !_fullscreen;
    _fullscreen = next;
    try {
      await windowManager.setFullScreen(next);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _seekBy(int seconds) {
    final d = player.state.duration;
    var target = player.state.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (d > Duration.zero && target > d) target = d;
    player.seek(target);
  }

  Map<ShortcutActivator, VoidCallback> get _keys => {
        const SingleActivator(LogicalKeyboardKey.space): () => player.playOrPause(),
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause): () => player.playOrPause(),
        const SingleActivator(LogicalKeyboardKey.keyK): () => player.playOrPause(),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _seekBy(-10),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _seekBy(10),
        const SingleActivator(LogicalKeyboardKey.keyJ): () => _seekBy(-10),
        const SingleActivator(LogicalKeyboardKey.keyL): () => _seekBy(10),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _setVolume(_volume + 5),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _setVolume(_volume - 5),
        const SingleActivator(LogicalKeyboardKey.keyF): () => _toggleFullscreen(),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) {
            _toggleFullscreen(false);
          } else {
            Navigator.of(context).maybePop();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyB): () => _setBrightness(_brightness + 5),
        const SingleActivator(LogicalKeyboardKey.keyB, shift: true): () => _setBrightness(_brightness - 5),
        const SingleActivator(LogicalKeyboardKey.keyM): () => _setVolume(_volume > 0 ? 0 : 100),
        const SingleActivator(LogicalKeyboardKey.keyN): () => _playNext(),
        const SingleActivator(LogicalKeyboardKey.keyP): () => _togglePip(),
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _zap(-1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () => _zap(1),
        const SingleActivator(LogicalKeyboardKey.channelUp): () => _zap(-1),
        const SingleActivator(LogicalKeyboardKey.channelDown): () => _zap(1),
        const SingleActivator(LogicalKeyboardKey.keyS): () {
          if (_showSkip) _skipIntro();
        },
      };

  List<Widget> _bottomBar() => [
        const MaterialDesktopPlayOrPauseButton(),
        const MaterialDesktopVolumeButton(),
        const MaterialDesktopPositionIndicator(),
        const Spacer(),
        IconButton(
          tooltip: 'F',
          onPressed: () => _toggleFullscreen(),
          icon: Icon(_fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
              color: Colors.white, size: 28),
        ),
      ];

  // ------------------------------------------------------ picture & sound

  void _flash(String text) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(Duration(milliseconds: 1300), () {
      if (mounted) setState(() => _toast = null);
    });
  }

  Future<void> _setBrightness(double v, {bool flash = true}) async {
    _brightness = v.clamp(-60, 60).toDouble();
    app.db.setKv('player_brightness', '${_brightness.round()}');
    try {
      final dynamic native = player.platform;
      await native.setProperty('brightness', '${_brightness.round()}');
    } catch (_) {}
    if (!mounted) return;
    if (flash) {
      _flash('☀  ${_brightness >= 0 ? '+' : ''}${_brightness.round()}');
    } else {
      setState(() {});
    }
  }

  Future<void> _setVolume(double v, {bool flash = true}) async {
    _volume = v.clamp(0, 100).toDouble();
    app.db.setKv('player_volume', '${_volume.round()}');
    await player.setVolume(_volume);
    if (!mounted) return;
    if (flash) {
      _flash('${_volume == 0 ? '🔇' : '🔊'}  ${_volume.round()}%');
    } else {
      setState(() {});
    }
  }

  // --------------------------------------------------------------------- UI

  List<Widget> _topBar(BuildContext context, {required bool fullscreen}) {
    final s = S.of(context);
    return [
      if (!fullscreen)
        IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: Icon(Icons.arrow_back_rounded, color: Colors.white),
          onPressed: () =>
              _fullscreen ? _toggleFullscreen(false) : Navigator.of(context).maybePop(),
        ),
      SizedBox(width: 8),
      Expanded(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(current.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    color: Colors.white, fontSize: 17, fontWeight: FontWeight.w800)),
            if ((current.isLive ? _epgLine(s) : current.subtitle) case final sub?)
              Text(sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Color(0xCCFFFFFF), fontSize: 13)),
          ],
        ),
      ),
      if (current.isLive && current.channels.length > 1) ...[
        IconButton(
          tooltip: 'PageUp',
          icon: Icon(Icons.keyboard_arrow_up_rounded, color: Colors.white),
          onPressed: () => _zap(-1),
        ),
        IconButton(
          tooltip: 'PageDown',
          icon: Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
          onPressed: () => _zap(1),
        ),
      ],
      if (_desktop)
        IconButton(
          tooltip: s.ar ? 'شاشة صغيرة (P)' : 'Picture-in-picture (P)',
          icon: Icon(Icons.picture_in_picture_alt_rounded, color: Colors.white),
          onPressed: _togglePip,
        ),
      IconButton(
        tooltip: s.ar ? 'الصوت والصورة' : 'Picture & sound',
        icon: Icon(Icons.tune_rounded, color: _panel ? kAccent : Colors.white),
        onPressed: () => setState(() => _panel = !_panel),
      ),
      if (current.queue.isNotEmpty)
        Padding(
          padding: EdgeInsetsDirectional.only(end: 8),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            onPressed: _playNext,
            icon: Icon(Icons.skip_next_rounded),
            label: Text(s.nextEpisode),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final desktopNormal = MaterialDesktopVideoControlsThemeData(
      toggleFullscreenOnDoublePress: false,
      keyboardShortcuts: _keys,
      bottomButtonBar: _bottomBar(),
      seekBarThumbColor: kAccent,
      seekBarPositionColor: kAccent,
      topButtonBar: _topBar(context, fullscreen: false),
    );
    final desktopFull = MaterialDesktopVideoControlsThemeData(
      toggleFullscreenOnDoublePress: false,
      keyboardShortcuts: _keys,
      bottomButtonBar: _bottomBar(),
      seekBarThumbColor: kAccent,
      seekBarPositionColor: kAccent,
      topButtonBar: _topBar(context, fullscreen: true),
    );
    final mobileNormal = MaterialVideoControlsThemeData(
      volumeGesture: true,
      brightnessGesture: true,
      seekBarThumbColor: kAccent,
      seekBarPositionColor: kAccent,
      topButtonBar: _topBar(context, fullscreen: false),
    );
    final mobileFull = MaterialVideoControlsThemeData(
      volumeGesture: true,
      brightnessGesture: true,
      seekBarThumbColor: kAccent,
      seekBarPositionColor: kAccent,
      topButtonBar: _topBar(context, fullscreen: true),
    );

    return CallbackShortcuts(
      bindings: {
        SingleActivator(LogicalKeyboardKey.keyB): () => _setBrightness(_brightness + 5),
        SingleActivator(LogicalKeyboardKey.keyB, shift: true): () =>
            _setBrightness(_brightness - 5),
        SingleActivator(LogicalKeyboardKey.keyM): () =>
            _setVolume(_volume > 0 ? 0 : 100),
        SingleActivator(LogicalKeyboardKey.equal): () => _setVolume(_volume + 5),
        SingleActivator(LogicalKeyboardKey.minus): () => _setVolume(_volume - 5),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
      backgroundColor: Colors.black,
      body: MaterialVideoControlsTheme(
        normal: mobileNormal,
        fullscreen: mobileFull,
        child: MaterialDesktopVideoControlsTheme(
          normal: desktopNormal,
          fullscreen: desktopFull,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Directionality(
                // Seek bars / transport controls stay LTR even in Arabic UI.
                textDirection: TextDirection.ltr,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onDoubleTap: _desktop ? () => _toggleFullscreen() : null,
                  child: Video(
                    controller: controller,
                    fill: Colors.black,
                    controls: _pip ? NoVideoControls : AdaptiveVideoControls,
                  ),
                ),
              ),
              if (_pip) _pipOverlay(),
              if (_toast != null)
                Align(
                  alignment: Alignment(0, -0.55),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(
                      color: kSurface.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(_toast!,
                        style: TextStyle(
                            color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
                  ),
                ),
              if (_panel && !_pip)
                PositionedDirectional(
                  top: 76,
                  end: 24,
                  bottom: 110,
                  child: _ControlsPanel(
                    player: player,
                    volume: _volume,
                    brightness: _brightness,
                    onVolume: (v) => _setVolume(v, flash: false),
                    onBrightness: (v) => _setBrightness(v, flash: false),
                    onClose: () => setState(() => _panel = false),
                  ),
                ),
              if (_reconnecting)
                Center(
                  child: Card(
                    color: kSurface.withValues(alpha: 0.85),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2.2, color: kAccent)),
                          SizedBox(width: 12),
                          Text('Reconnecting…', style: TextStyle(color: Colors.white)),
                        ],
                      ),
                    ),
                  ),
                ),
              if (!_pip) PositionedDirectional(
                end: 36,
                bottom: 96,
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: 220),
                  child: _showNext
                      ? _OverlayButton(
                          key: ValueKey('next'),
                          icon: Icons.skip_next_rounded,
                          label: S.of(context).nextEpisode,
                          primary: true,
                          onTap: _playNext,
                        )
                      : _showSkip
                          ? _OverlayButton(
                              key: ValueKey('skip'),
                              icon: Icons.fast_forward_rounded,
                              label: S.of(context).ar ? 'تخطي المقدمة' : 'Skip intro',
                              onTap: _skipIntro,
                            )
                          : SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ),
        ),
      ),
    );
  }
}

class _OverlayButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;

  const _OverlayButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: primary ? Colors.white : kSurface2.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: primary ? Colors.white : Color(0x80FFFFFF)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: primary ? Colors.black : Colors.white),
              SizedBox(width: 10),
              Text(label,
                  style: TextStyle(
                    color: primary ? Colors.black : Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  )),
            ],
          ),
        ),
      ),
    );
  }
}


/// Side panel: volume, brightness, audio language and subtitles.
class _ControlsPanel extends StatelessWidget {
  final Player player;
  final double volume;
  final double brightness;
  final ValueChanged<double> onVolume;
  final ValueChanged<double> onBrightness;
  final VoidCallback onClose;

  const _ControlsPanel({
    required this.player,
    required this.volume,
    required this.brightness,
    required this.onVolume,
    required this.onBrightness,
    required this.onClose,
  });

  String _trackLabel(String id, String? title, String? lang, bool ar) {
    if (id == 'no') return ar ? 'بدون' : 'Off';
    if (id == 'auto') return ar ? 'تلقائي' : 'Auto';
    final parts = [if (title != null && title.isNotEmpty) title, if (lang != null && lang.isNotEmpty) lang.toUpperCase()];
    return parts.isEmpty ? '#$id' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;
    final tracks = player.state.tracks;
    final current = player.state.track;
    final audio = tracks.audio.where((t) => t.id != 'no').toList();
    final subs = tracks.subtitle;

    Widget label(String t) => Padding(
          padding: EdgeInsets.only(top: 14, bottom: 6),
          child: Text(t, style: TextStyle(color: kMuted, fontSize: 13, fontWeight: FontWeight.w700)),
        );

    Widget option(String text, bool selected, VoidCallback onTap) => InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            child: Row(children: [
              Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 18, color: selected ? kAccent : kMuted),
              SizedBox(width: 10),
              Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ]),
          ),
        );

    return Directionality(
      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        width: 320,
        padding: EdgeInsets.fromLTRB(18, 12, 18, 12),
        decoration: BoxDecoration(
          color: kSurface.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: kStroke),
          boxShadow: [BoxShadow(color: Color(0x99000000), blurRadius: 24)],
        ),
        child: ListView(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          children: [
            Row(children: [
              Text(ar ? 'الصوت والصورة' : 'Picture & sound',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              Spacer(),
              IconButton(onPressed: onClose, icon: Icon(Icons.close_rounded)),
            ]),
            label(ar ? 'مستوى الصوت' : 'Volume'),
            Row(children: [
              IconButton(
                onPressed: () => onVolume(volume > 0 ? 0 : 100),
                icon: Icon(volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded),
              ),
              Expanded(
                child: Slider(
                  value: volume.clamp(0, 100).toDouble(),
                  max: 100,
                  activeColor: kAccent,
                  onChanged: onVolume,
                ),
              ),
              SizedBox(width: 38, child: Text('${volume.round()}')),
            ]),
            label(ar ? 'الإضاءة' : 'Brightness'),
            Row(children: [
              IconButton(
                onPressed: () => onBrightness(0),
                tooltip: ar ? 'إعادة ضبط' : 'Reset',
                icon: Icon(Icons.brightness_6_rounded),
              ),
              Expanded(
                child: Slider(
                  value: brightness.clamp(-60, 60).toDouble(),
                  min: -60,
                  max: 60,
                  activeColor: kAccent,
                  onChanged: onBrightness,
                ),
              ),
              SizedBox(width: 38, child: Text('${brightness.round()}')),
            ]),
            if (audio.length > 1) ...[
              label(ar ? 'الصوت' : 'Audio'),
              for (final t in audio)
                option(_trackLabel(t.id, t.title, t.language, ar), current.audio.id == t.id,
                    () => player.setAudioTrack(t)),
            ],
            if (subs.length > 1) ...[
              label(ar ? 'الترجمة' : 'Subtitles'),
              for (final t in subs)
                option(_trackLabel(t.id, t.title, t.language, ar), current.subtitle.id == t.id,
                    () => player.setSubtitleTrack(t)),
            ],
            SizedBox(height: 8),
            Text(
              ar
                  ? 'اختصارات: B / Shift+B للإضاءة · + / − للصوت · M كتم'
                  : 'Shortcuts: B / Shift+B brightness · + / − volume · M mute',
              style: TextStyle(color: kMuted, fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }
}
