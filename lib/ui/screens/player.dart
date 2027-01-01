import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io' show File, Platform;
import 'dart:ui' show AppExitResponse, ImageFilter;

import 'package:flutter/gestures.dart'
    show PointerPanZoomEndEvent, PointerPanZoomStartEvent, PointerPanZoomUpdateEvent, PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:window_manager/window_manager.dart';

import '../../platform/mac_bridge.dart';
import '../../core/strings.dart';
import '../../core/intro_timing.dart';
import '../../core/player_ui.dart';
import '../../core/buffer_profile.dart';
import '../../core/live_reconnect.dart';
import '../../core/smart_names.dart';
import '../../core/theme.dart';
import '../../data/epg_repo.dart' show EpgProgram;
import '../../data/models.dart';
import '../../data/progress_repo.dart';
import '../../data/trakt.dart';
import '../../state/app_state.dart';
import '../../data/xtream_api.dart';
import '../../core/normalize.dart';
import '../launcher.dart' show liveRequest, episodeRequestAt, showTmdbFrom, fmtClock, askResume;
import '../widgets/cached_image.dart';
import '../widgets/cards.dart' show ProgressBar, showQualityMenu;
import '../widgets/reconnect_chip.dart';
import '../widgets/subtitle_search.dart';
import '../widgets/rating_dialog.dart';
import '../widgets/stream_preview.dart';
import '../widgets/ui_kit.dart';
import '../play_request.dart';
import '../widgets/mac_icons.dart';

class PlayerScreen extends StatefulWidget {
  final PlayRequest request;
  PlayerScreen({super.key, required this.request});

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WindowListener {
  final AppState app = AppState.instance;
  late final Player player = Player(
    configuration: PlayerConfiguration(bufferSize: 64 * 1024 * 1024),
  );
  late final VideoController controller = VideoController(player);

  late PlayRequest current;
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _saveTimer;
  String? _lastSavedKey;
  int _lastSavedPosMs = -1;
  Timer? _zapTimer;
  Timer? _sleepTimer;
  int _sleepMinutes = 0; // 0 = off
  late final AppLifecycleListener _lifecycle;
  late final NowPlayingSession _nowPlaying;

  // Seek bar hover: time label, plus a frame preview when the account
  // allows a second stream (a second stream could otherwise end this one).
  final PreviewPlayer _seekPreview = PreviewPlayer();
  bool _seekPreviewAllowed = false;
  // Hover/drag live in notifiers so scrubbing rebuilds only the bar and
  // its bubble, never the whole player screen.
  final ValueNotifier<double?> _scrubHover = ValueNotifier(null);
  final ValueNotifier<double?> _scrubDrag = ValueNotifier(null);
  // True between drag start/end, so a tap-cancel (drag won the gesture
  // arena) doesn't clear the drag's preview.
  bool _scrubDragging = false;
  final FocusNode _seekFocus = FocusNode(debugLabel: 'seek bar');
  List<({int startMs, String title})> _chapters = const [];

  // Friendly VOD error card (replaces the raw mpv snackbar).
  String? _vodError;
  int _vodErrorResumeMs = 0;
  bool _errorDetailsOpen = false;

  // Playback stats overlay (I key), polled at 1 Hz only while visible.
  bool _showStats = false;
  Timer? _statsTimer;
  final ValueNotifier<List<(String, String)>> _stats = ValueNotifier(const []);

  // Live reconnect countdown shown under the reconnect chip.
  DateTime? _reconnectAt;
  Timer? _countdownTimer;
  final ValueNotifier<int> _reconnectInSec = ValueNotifier(0);

  ScrobbleTarget? _target;
  bool _scrobbling = false;
  bool _traktStopSent = false;
  bool _markedWatched = false;
  bool _ended = false;
  bool _ready = false;
  bool _closing = false;
  int _session = 0;

  // Skip-intro / up-next overlay state
  int? _introStartMs;
  int? _introEndMs;
  int _lastPosMs = 0;
  int _naturalMs = 0;
  // _onPosition throttle (~4 Hz): raw position is tracked per emission,
  // the expensive checks run at most every 250 ms (jumps/transitions
  // always run immediately).
  final Stopwatch _positionClock = Stopwatch()..start();
  int _lastPositionProcessMs = -1000;
  int _lastProcessedPosMs = 0;
  bool _showSkip = false;
  bool _showNext = false;
  bool _showCredits = false;
  int? _creditsStartMs;
  bool _autoplayCancelled = false;
  bool _autoSkipped = false;

  // Picture / audio preferences (persisted)
  late BoxFit _fit = switch (app.db.getKv('video_fit')) { 'cover' => BoxFit.cover, 'fill' => BoxFit.fill, _ => BoxFit.contain };
  late double _subScale = double.tryParse(app.db.getKv('sub_scale') ?? '') ?? 1.0;
  late bool _subBox = app.db.getKv('sub_back') == '1';
  late String _subColor = app.db.getKv('sub_color') == 'yellow' ? 'yellow' : 'white';
  late int _subPos = (int.tryParse(app.db.getKv('sub_pos') ?? '') ?? 100).clamp(60, 100);
  // Night mode: evens out loud and quiet parts (mpv dynaudnorm filter).
  late bool _nightAudio = app.db.getKv('audio_night') == '1';
  // Deinterlace for 1080i/576i live channels that show comb lines on motion.
  late bool _deinterlace = app.db.getKv('deinterlace') == '1';
  // Hand-marked credits start for this show, as time before the end.
  int? _creditsLeftMs;
  double _subDelay = 0;
  double _audioDelay = 0;
  Offset _lastMouse = Offset.zero;
  bool _channelsOpen = false;
  PlayRequest? _previousChannel;

  // Zap banner (channel-change info, independent of chrome auto-hide).
  bool _zapBanner = false;
  Timer? _zapBannerTimer;

  // Channel drawer: search + grouping + now-programme cache (one batched
  // query per open/minute, never SQL in row build).
  final _channelSearchCtrl = TextEditingController();
  final _channelSearchFocus = FocusNode();
  String _channelQuery = '';
  int _channelGroup = 0; // 0 all, 1 favorites, 2 recents
  Set<int> _favChannelIds = const {};
  Map<int, EpgProgram> _drawerNow = const {};
  int _drawerEpgMinute = -1;

  // Digit-entry zap (type a channel number, TiviMate-style).
  static const _digitKeys = [
    LogicalKeyboardKey.digit0, LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3, LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6, LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];
  static const _numpadKeys = [
    LogicalKeyboardKey.numpad0, LogicalKeyboardKey.numpad1, LogicalKeyboardKey.numpad2,
    LogicalKeyboardKey.numpad3, LogicalKeyboardKey.numpad4, LogicalKeyboardKey.numpad5,
    LogicalKeyboardKey.numpad6, LogicalKeyboardKey.numpad7, LogicalKeyboardKey.numpad8,
    LogicalKeyboardKey.numpad9,
  ];
  String _digitEntry = '';
  Timer? _digitTimer;

  // Picture / sound controls
  bool _panel = false;
  bool _tracksOpen = false;
  // Tracks/volume changes rebuild only the panel / volume control via
  // these notifiers, never the whole player screen.
  final ValueNotifier<int> _tracksTick = ValueNotifier(0);
  late final ValueNotifier<double> _volumeListenable = ValueNotifier(_volume);
  late double _brightness = double.tryParse(app.db.getKv('player_brightness') ?? '') ?? 0;
  late double _volume = double.tryParse(app.db.getKv('player_volume') ?? '') ?? 100;
  double _unmuteVolume = 100;

  // Two-finger trackpad swipe: seeks on-demand video, zaps live channels.
  static const _swipeSeekStep = 120.0; // px of swipe per 10 s
  static const _swipeZap = 160.0;
  Offset _swipe = Offset.zero;
  Duration? _swipeBase;
  int _swipeSteps = 0;
  String? _toast;
  Timer? _toastTimer;

  // Transient center/side feedback (play pulse, seek ripple, level bars).
  // A ValueNotifier so feedback never rebuilds the whole player.
  final ValueNotifier<_Feedback?> _feedback = ValueNotifier(null);
  Timer? _feedbackTimer;
  int _seekAccum = 0;
  Timer? _seekAccumTimer;
  Offset? _doubleTapPos;

  @override
  void initState() {
    super.initState();
    // Full screen can also change from outside: the green button, the
    // View menu (Ctrl+Cmd+F) or a swipe on Mac. Keep the player in step.
    if (_desktop) windowManager.addListener(this);
    current = widget.request;
    app.playbackStarted();
    if (!current.isLive && app.db.getKv('seek_preview') != '0') {
      app.maxConnections().then((n) {
        if (mounted && n >= 2) setState(() => _seekPreviewAllowed = true);
      });
    }

    _subs.add(player.stream.playing.listen(_onPlaying));
    _subs.add(player.stream.position.listen(_onPosition));
    _subs.add(player.stream.tracks.listen((t) {
      // Panel-local: bump a tick the open popover/panel listens to; no setState.
      _tracksTick.value++;
      _restoreTracks(t);
    }));
    _subs.add(player.stream.volume.listen((v) {
      if (_volume > 100 && v >= 100) return; // boosted volume is set through mpv
      _volume = v;
      if (_volumeListenable.value != v) _volumeListenable.value = v;
    }));
    _subs.add(player.stream.completed.listen((done) {
      if (done) _onCompleted();
    }));
    _subs.add(player.stream.error.listen((err) {
      if (!mounted || err.isEmpty) return;
      if (current.isLive) {
        _liveFailure();
        return;
      }
      unawaited(_onVodError(err));
    }));

    // Periodic checkpoint so at most a few seconds are ever lost.
    _saveTimer = Timer.periodic(Duration(seconds: 10), (_) => _save(notify: false, autosave: true));

    // macOS: media keys / AirPods / Control Center + no display sleep.
    _nowPlaying = NowPlayingSession(
      playing: player.stream.playing,
      duration: player.stream.duration,
      position: player.stream.position,
      item: () => NowPlayingItem(
        title: current.title,
        subtitle: current.subtitle,
        artwork: current.image,
        live: current.isLive,
      ),
      actions: NowPlayingActions(
        toggle: () {
          if (!_closing) _togglePlayback();
        },
        next: () {
          if (_closing) return;
          if (current.isLive) {
            _zap(1);
          } else {
            _playNext();
          }
        },
        previous: () {
          if (_closing) return;
          if (current.isLive) {
            _zap(-1);
          } else {
            _seekBy(-10);
          }
        },
        seekTo: (d) {
          if (!_closing && !_ended) unawaited(_seekTo(d));
        },
      ),
    );

    _subs.add(app.commands.stream.listen((c) {
      if (!mounted || _closing) return;
      switch (c) {
        case AppCommand.playPause:
          _togglePlayback();
        case AppCommand.nextChannel:
          if (current.isLive) _zap(1);
        case AppCommand.previousChannel:
          if (current.isLive) _zap(-1);
        case AppCommand.fullscreen:
          unawaited(_toggleFullscreen());
        default:
          break;
      }
    }));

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
    _poke();
    // 1s watchdog: with a 5s stall timeout, a 2s tick could add up to 2s of
    // frozen picture before recovery even starts. The check is a no-op
    // unless a live channel is playing/recovering.
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) => _checkLiveStall());
  }

  // ---------------------------------------------------------------- playback

  late final Future<void> _configured;
  Future<void> _openQueue = Future<void>.value();
  // A native open is in flight (its session may already be superseded).
  bool _nativeOpening = false;
  int _nativeOpenSession = 0;
  // Last live/VOD tuning profile applied in _open; zapping within the same
  // profile skips re-applying identical mpv properties. Null until first open.
  String? _appliedProfileKey;
  // VOD in PiP / a small window uses bilinear scaling (spline36 buys nothing
  // at that size and costs GPU); full-size VOD restores spline36. Tracked so
  // resize/PiP/fullscreen transitions only pay the property round-trips when
  // the scaler actually flips, and folded into the profile key in _open.
  bool _cheapScaler = false;
  double _lastWidth = double.infinity;
  // Live auto-reconnect (see LiveReconnectPolicy).
  final LiveReconnectPolicy _live = LiveReconnectPolicy();
  Timer? _reconnectTimer;
  Timer? _watchdog;
  bool _reopening = false;
  bool _userPaused = false;

  /// libmpv tuning for IPTV: big read-ahead buffer, wait for a few seconds
  /// of data before starting, and transparent reconnects on network drops.
  Future<void> _configure() async {
    final props = <String, String>{
      'cache': 'yes',
      'cache-secs': '60',
      'demuxer-max-bytes': '128MiB',
      'demuxer-max-back-bytes': '32MiB',
      'demuxer-readahead-secs': '30',
      'cache-pause-initial': 'yes',
      'cache-pause-wait': '2',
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
      // Up to 200% volume for quiet channels.
      'volume-max': '200',
      // Preferred languages (auto-picks Arabic audio / subtitles when present).
      'alang': app.db.getKv('audio_lang') == 'auto' ? '' : (app.db.getKv('audio_lang') ?? 'ara,ar,arabic,egy'),
      'slang': app.db.getKv('sub_lang') == 'no' ? '' : (app.db.getKv('sub_lang') ?? 'ara,ar,arabic'),
      // Exact-name sidecar matching only: every source is HTTP (no local
      // files to fuzzy-match), external subs are attached explicitly, and
      // embedded-track auto-pick (incl. Arabic forced) is slang's job.
      'sub-auto': 'exact',
      'sub-scale': _subScale.toStringAsFixed(2),
      'sub-font-size': '46',
      'sub-border-size': '3',
      'sub-shadow-offset': '1',
      'sub-color': _subColor == 'yellow' ? '#FFFF00' : '#FFFFFF',
      'sub-pos': '$_subPos',
      // Optional box behind subtitles (Settings → Playback / tracks panel).
      if (_subBox) ...{
        'sub-border-style': 'opaque-box',
        'sub-back-color': '0.0/0.0/0.0/0.62',
        'sub-shadow-offset': '0',
      },
      if (_nightAudio) 'af': nightAudioFilter,
      if (_deinterlace) 'deinterlace': 'yes',
    };
    try {
      if (_volume <= 100) await player.setVolume(_volume);
    } catch (_) {}
    try {
      final dynamic native = player.platform;
      Future<void> setProp(String key, String value) async {
        try {
          await native.setProperty(key, value);
        } catch (_) {}
      }

      // These properties are independent of each other, so apply them
      // concurrently instead of paying a round-trip per property. Volume
      // above 100 stays after the wait: it depends on 'volume-max' landing.
      await Future.wait([
        setProp('brightness', '${_brightness.round()}'),
        if (app.db.getKv('sub_lang') == 'no') setProp('sid', 'no'),
        for (final e in props.entries) setProp(e.key, e.value),
      ]);
      if (_volume > 100) await native.setProperty('volume', '${_volume.round()}');
    } catch (_) {}
  }

  bool get _wantCheapScaler => !current.isLive && (_pip || _lastWidth < 900);

  /// Flip VOD scaling between spline36 (full-size) and bilinear (PiP / small
  /// window). Live is always bilinear via its profile, so this is VOD-only.
  Future<void> _syncScaler() async {
    final cheap = _wantCheapScaler;
    if (cheap == _cheapScaler || current.isLive) return;
    _cheapScaler = cheap;
    // Keep the profile cache honest: the next _open must not skip
    // re-applying (or wrongly re-apply) scaler properties.
    if (_appliedProfileKey?.startsWith('vod') ?? false) {
      _appliedProfileKey = cheap ? 'vod-small' : 'vod';
    }
    try {
      final dynamic native = player.platform;
      await Future.wait<void>([
        native.setProperty('scale', cheap ? 'bilinear' : 'spline36'),
        native.setProperty('cscale', cheap ? 'bilinear' : 'spline36'),
        native.setProperty('dscale', cheap ? 'bilinear' : 'mitchell'),
      ]);
    } catch (_) {}
  }

  /// Cancels a pending live reconnect (attempt + countdown). Called when
  /// the user pauses, so a reconnect can never un-pause them, and when a
  /// fresh open supersedes the pending attempt. The policy forgets the
  /// pending attempt too, so the stall watchdog can schedule a new one
  /// after resume instead of waiting on a cancelled timer.
  void _cancelReconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _reconnectAt = null;
    _reconnectInSec.value = 0;
    _live.cancelPending();
  }

  /// Live channels: a dropped, ended or stalled stream is reopened with
  /// backoff for as long as the player is open (never while the user has
  /// paused it).
  void _liveFailure() {
    if (_closing || !current.isLive || _userPaused) return;
    final delay = _live.onFailure(DateTime.now());
    if (delay == null) return;
    final request = current;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () => unawaited(_reopenLive(request)));
    _reconnectAt = DateTime.now().add(delay);
    _reconnectInSec.value = delay.inSeconds;
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      final at = _reconnectAt;
      if (at == null) return;
      final left = at.difference(DateTime.now()).inSeconds;
      _reconnectInSec.value = left < 0 ? 0 : left;
    });
    if (mounted) setState(() {});
  }

  void _checkLiveStall() {
    if (_closing || !current.isLive || _reopening) return;
    if (_live.isStalled(DateTime.now(), wantsPlayback: !_userPaused)) _liveFailure();
  }

  Future<void> _reopenLive(PlayRequest request) async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    // A user pause wins over any reconnect, however it was triggered
    // (timer, retry button, a lookup that was already in flight).
    if (_closing || _reopening || _userPaused || !identical(request, current)) return;
    // Smart playlists: after 3 failed attempts on this quality, fall back to
    // the next quality of the same channel that hasn't been tried yet.
    final variants = _variants;
    var movedToVariant = false;
    if (_live.attempts >= 3 && variants.length > 1) {
      _triedVariants.add(request.id);
      final nextId = nextUntried([for (final v in variants) v.id], _triedVariants);
      if (nextId != null) {
        final v = variants.firstWhere((m) => m.id == nextId);
        request = request.copyWith(id: v.id, url: app.api.liveUrl(v.id));
        setState(() => current = request);
        _flash(qualityLabel(v.quality));
        movedToVariant = true;
      }
    }
    // Every quality of this channel failed 3 times: play the same channel
    // from another saved playlist, if one has it.
    if (!movedToVariant && _live.attempts >= 3) {
      final src = await _peerFor(request);
      if (_closing || _userPaused || !identical(request, current)) return;
      if (src != null) {
        request = request.copyWith(url: src.url);
        setState(() => current = request);
        _announcePeer(src);
      }
    }
    _reopening = true;
    try {
      await _open(request, reconnect: true);
    } catch (_) {
      // The stall watchdog / error stream schedules the next attempt.
    } finally {
      _reopening = false;
    }
    if (_closing || !identical(request, current)) return;
    if (_userPaused) {
      // Paused while the reopen was loading: the open may have landed
      // after the pause, so re-assert it instead of un-pausing the user.
      unawaited(player.pause());
      return;
    }
    _live.onReopened(DateTime.now());
    if (mounted) setState(() {});
  }

  /// Other qualities of the current live channel (best first), if grouped,
  /// or the other copies of the current movie (HD, 4K…).
  List<MediaItem> get _variants => current.isLive
      ? (liveVariants[current.id] ?? const [])
      : (current.kind == 'movie' ? _movieCopies : const []);
  List<MediaItem> _movieCopies = const [];
  ({int forId, String key})? _hideOnReady;
  final Set<int> _triedVariants = {};

  /// Manual quality pick from the player's quality chip.
  void _pickVariant(MediaItem v) {
    if (_closing || v.id == current.id) return;
    _triedVariants.clear();
    _cancelReconnect();
    if (current.kind == 'movie') {
      // Another copy of the same film: carry on from the same moment.
      final pos = player.state.position.inMilliseconds;
      _save();
      // Same moment, same audio, subtitles and speed on the new copy.
      final a = player.state.track.audio, st = player.state.track.subtitle;
      _carryTracks = {
        if (a.id != 'auto' && a.id != 'no') 'a': {'l': a.language, 't': a.title},
        if (st.id == 'no') 's': {'off': true} else if (st.id != 'auto') 's': {'l': st.language, 't': st.title},
      };
      final copy = current.copyWith(id: v.id);
      app.db.setKv(_speedKey(copy), _speed == 1.0 ? null : '$_speed');
      // The copy you switch to carries the progress; the old copy leaves
      // Continue Watching so the film shows once, but only once the new
      // copy actually plays (see _open), so a copy that fails loses nothing.
      _hideOnReady = (forId: v.id, key: movieKey(current.id));
      setState(() => current = current.copyWith(
          id: v.id, url: app.api.movieUrl(v.id, v.ext ?? 'mp4'), ext: v.ext, startMs: pos));
      _flash(qualityLabel(v.quality));
      unawaited(_open(current));
      return;
    }
    setState(() => current = current.copyWith(id: v.id, url: app.api.liveUrl(v.id)));
    unawaited(_open(current));
  }

  /// "Retry now" on the reconnect overlay.
  void _retryLiveNow() {
    if (_closing || _reopening || _userPaused || !current.isLive) return;
    _countdownTimer?.cancel();
    _reconnectAt = null;
    _reconnectInSec.value = 0;
    unawaited(_reopenLive(current));
  }

  // Other playlists already tried for the item now playing ("kind:id").
  final Set<String> _peersTried = {};
  String _peersTriedFor = '';
  bool _peerLookup = false;

  /// The same title in another saved playlist that has not been tried yet
  /// for [r], or null. The active playlist stays as it is: only the stream
  /// URL changes, so progress and Continue Watching keep the original item.
  Future<PeerSource?> _peerFor(PlayRequest r) async {
    if (_closing || _peerLookup) return null;
    final key = '${r.kind}:${r.id}';
    if (_peersTriedFor != key) {
      _peersTriedFor = key;
      _peersTried.clear();
    }
    _peerLookup = true;
    try {
      final src = await app.findInOtherPlaylists(
        kind: r.kind,
        title: r.title,
        year: r.year,
        // An episode's tmdb is the show's; the series match needs it too.
        tmdb: r.tmdb,
        season: r.season,
        episode: r.episode,
        skip: {..._peersTried},
      );
      if (src == null || !mounted || _closing || !identical(r, current)) return null;
      _peersTried.add(src.account.id);
      return src;
    } catch (_) {
      return null;
    } finally {
      _peerLookup = false;
    }
  }

  void _announcePeer(PeerSource src) {
    if (!mounted) return;
    final ar = S.of(context).ar;
    _flash(ar ? 'مش شغال هنا، بيشتغل من «${src.account.name}»' : 'Playing from "${src.account.name}" instead',
        duration: const Duration(seconds: 3));
  }

  /// On-demand error: first try the same title from another saved
  /// playlist, resuming at the same spot; show the error card only when
  /// no other playlist has it or the drop looks like the network.
  Future<void> _onVodError(String err) async {
    final request = current;
    final pos = player.state.position.inMilliseconds;
    final resumeMs = pos > 0 ? pos : _lastPosMs;
    // A drop in the middle of playback is usually the connection, not a
    // missing file, so it keeps the card's "Resume" on the same playlist.
    if (!(resumeMs > 0 && isNetworkPlaybackError(err))) {
      final src = await _peerFor(request);
      if (_closing || !mounted || !identical(request, current)) return;
      if (src != null) {
        final next = request.copyWith(url: src.url, startMs: resumeMs);
        setState(() {
          _vodError = null;
          current = next;
        });
        _announcePeer(src);
        unawaited(_open(next));
        return;
      }
    }
    if (mounted && !_closing) _offerResumeAfterError(err);
  }

  /// On-demand: a playback error shows a friendly card (plain-language
  /// cause, resume, raw mpv text collapsed under Details) instead of
  /// dumping the raw error into a snackbar.
  void _offerResumeAfterError(String err) {
    final pos = player.state.position.inMilliseconds;
    _vodErrorResumeMs = pos > 0 ? pos : _lastPosMs;
    _errorDetailsOpen = false;
    if (mounted) setState(() => _vodError = err);
    _poke();
  }

  void _retryAfterError() {
    final resumeMs = _vodErrorResumeMs;
    setState(() => _vodError = null);
    if (_closing || current.isLive) return;
    setState(() => current = current.copyWith(startMs: resumeMs));
    unawaited(_open(current));
  }

  /// Maps raw mpv/ffmpeg errors to a cause a person can act on.
  String _friendlyError(String err, bool ar) {
    final e = err.toLowerCase();
    bool has(List<String> words) => words.any(e.contains);
    if (has(['403', '401', 'forbidden', 'unauthorized', 'access denied'])) {
      return ar
          ? 'المزوّد رفض الاتصال. ممكن يكون الرابط انتهى أو وصلت لحد الاتصالات المسموح.'
          : 'The provider refused the connection. The link may have expired, or you hit your connection limit.';
    }
    if (has(['404', 'not found', 'no such file'])) {
      return ar
          ? 'الملف مش موجود عند المزوّد دلوقتي. جرّب نسخة تانية أو ارجع بعد شوية.'
          : 'This file is not available from the provider right now. Try another version or come back later.';
    }
    if (has(['timeout', 'timed out', 'connection', 'network', 'resolve', 'dns', 'unreachable', 'reset by peer', 'eof'])) {
      return ar
          ? 'الاتصال اتقطع أثناء التحميل. اتأكد من النت وحاول تاني، هنكمّل من نفس المكان.'
          : 'The connection dropped while loading. Check your internet and retry — playback resumes where it stopped.';
    }
    if (has(['codec', 'decode', 'format', 'unsupported', 'invalid data', 'moov'])) {
      return ar
          ? 'صيغة الملف ده مش مدعومة على الجهاز. جرّب نسخة بجودة تانية لو متاحة.'
          : 'This file format is not supported on this device. Try another quality version if one is available.';
    }
    return ar
        ? 'حصلت مشكلة أثناء التشغيل. حاول تاني، وهنكمّل من نفس المكان.'
        : 'Something went wrong during playback. Retry and it will resume where it stopped.';
  }

  Widget _errorCard(S s) {
    final err = _vodError!;
    return Center(
      child: Directionality(
        textDirection: s.ar ? TextDirection.rtl : TextDirection.ltr,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          margin: const EdgeInsets.all(24),
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
          decoration: BoxDecoration(
            color: const Color(0xF215171D),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.error_outline_rounded, color: Color(0xFFE5243B), size: 26),
              const SizedBox(width: 10),
              Expanded(child: Text(s.playbackError,
                  style: const TextStyle(color: kOnMedia, fontSize: 19, fontWeight: FontWeight.w800))),
              IconButton(
                tooltip: s.ar ? 'إغلاق' : 'Dismiss',
                onPressed: () => setState(() => _vodError = null),
                icon: const Icon(Icons.close_rounded, color: kOnMediaMuted, size: 20),
              ),
            ]),
            const SizedBox(height: 8),
            Text(_friendlyError(err, s.ar),
                style: const TextStyle(color: kOnMediaMuted, fontSize: 14.5, height: 1.45)),
            const SizedBox(height: 18),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                onPressed: _retryAfterError,
                icon: const Icon(Icons.replay_rounded),
                label: Text(_vodErrorResumeMs > 5000
                    ? (s.ar ? 'كمّل من ${fmtClock(_vodErrorResumeMs)}' : 'Resume at ${fmtClock(_vodErrorResumeMs)}')
                    : (s.ar ? 'حاول تاني' : 'Retry')),
              ),
              if (_variants.length > 1)
                Builder(builder: (context) {
                  final (next, lower) = fallbackCopy(_variants, current.id);
                  return OutlinedButton.icon(
                    onPressed: next == null
                        ? null
                        : () {
                            setState(() => _vodError = null);
                            _pickVariant(next);
                          },
                    icon: const Icon(Icons.high_quality_rounded),
                    // Say "lower" only when it is lower.
                    label: Text(lower
                        ? (s.ar ? 'جودة أقل' : 'Try lower quality')
                        : (s.ar ? 'جرّب نسخة تانية' : 'Try another copy')),
                  );
                }),
              OutlinedButton(
                onPressed: () => Navigator.of(context).maybePop(),
                child: Text(s.ar ? 'رجوع' : 'Back'),
              ),
            ]),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () => setState(() => _errorDetailsOpen = !_errorDetailsOpen),
              icon: Icon(_errorDetailsOpen ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
              label: Text(s.ar ? 'التفاصيل' : 'Details'),
            ),
            if (_errorDetailsOpen)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(err,
                    style: const TextStyle(color: kOnMediaMuted, fontSize: 12, fontFamily: 'monospace')),
              ),
          ]),
        ),
      ),
    );
  }

  /// OpenSubtitles search for the current movie / episode; the picked
  /// .srt is attached as an external subtitle track.
  Future<void> _searchSubtitles() async {
    final key = app.openSubtitlesKey;
    final r = current;
    if (key == null || r.isLive) return;
    setState(() {
      _panel = false;
      _tracksOpen = false;
    });
    final file = await showModalBottomSheet<File>(
      context: context,
      isScrollControlled: true,
      builder: (_) => SubtitleSearchPanel(
        apiKey: key,
        title: r.title,
        year: r.year,
        tmdbId: r.tmdb,
        season: r.season,
        episode: r.episode,
      ),
    );
    if (file == null || !mounted || !identical(r, current)) return;
    final ar = S.of(context).ar;
    _flash(ar ? 'جاري إضافة الترجمة…' : 'Adding subtitles…',
        duration: const Duration(seconds: 15));
    _live.suppressStall(DateTime.now());
    try {
      await player.setSubtitleTrack(SubtitleTrack.uri(file.uri.toString(), title: 'OpenSubtitles'));
      if (!mounted || !identical(r, current)) return;
      _flash(ar ? 'تمت إضافة الترجمة' : 'Subtitles added');
    } catch (_) {
      if (!mounted || !identical(r, current)) return;
      _flash(ar ? 'معرفناش نضيف الترجمة' : 'Could not add subtitles');
    } finally {
      _live.suppressStall(DateTime.now());
    }
  }

  // Audio / subtitle choice remembered per series (by language and title,
  // since track ids differ between episodes), restored once per episode.
  bool _tracksRestored = false;

  String? _trackKey(String kind) {
    final r = current;
    return r.isLive || r.seriesId == null ? null : 'track_$kind:${r.seriesId}';
  }

  void _rememberTrack(String kind, {String? language, String? title, bool off = false}) {
    final key = _trackKey(kind);
    if (key == null) return;
    app.db.setKv(key, jsonEncode({'l': language, 't': title, if (off) 'off': true}));
  }

  /// Audio and subtitle picked on the copy you switched away from (a film's
  /// HD → 4K), carried to the new copy once.
  Map<String, Map<String, dynamic>>? _carryTracks;

  Map<String, dynamic>? _remembered(String kind) {
    final carried = _carryTracks?[kind];
    if (carried != null) return carried;
    final key = _trackKey(kind);
    final raw = key == null ? null : app.db.getKv(key);
    if (raw == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> _restoreTracks(Tracks t) async {
    if (_tracksRestored) return;
    final a = _remembered('a');
    final sub = _remembered('s');
    if (a == null && sub == null) {
      _tracksRestored = true;
      _carryTracks = null;
      return;
    }
    final audio = t.audio.where((x) => x.id != 'auto' && x.id != 'no').toList();
    final subs = t.subtitle.where((x) => x.id != 'auto' && x.id != 'no').toList();
    if (audio.isEmpty) return; // track list not loaded yet
    _tracksRestored = true;
    _carryTracks = null;
    if (a != null) {
      final i = matchTrack([for (final x in audio) (id: x.id, title: x.title, language: x.language)],
          language: a['l'] as String?, title: a['t'] as String?);
      if (i != null && player.state.track.audio.id != audio[i].id) {
        try {
          await player.setAudioTrack(audio[i]);
        } catch (_) {}
      }
    }
    if (sub != null) {
      try {
        if (sub['off'] == true) {
          await player.setSubtitleTrack(SubtitleTrack.no());
        } else {
          final i = matchTrack([for (final x in subs) (id: x.id, title: x.title, language: x.language)],
              language: sub['l'] as String?, title: sub['t'] as String?);
          if (i != null && player.state.track.subtitle.id != subs[i].id) {
            await player.setSubtitleTrack(subs[i]);
          }
        }
      } catch (_) {}
    }
  }

  /// Awaited audio switch for the tracks popover: true on success. A switch
  /// can rebuffer for a few seconds, so stall detection is suppressed
  /// before and after; failure is flashed instead of failing silently.
  Future<bool> _switchAudioTrack(AudioTrack t) async {
    final r = current;
    _live.suppressStall(DateTime.now());
    try {
      await player.setAudioTrack(t);
      if (t.id != 'auto' && t.id != 'no') _rememberTrack('a', language: t.language, title: t.title);
      return true;
    } catch (_) {
      if (mounted && identical(r, current)) {
        _flash(S.of(context).ar ? 'معرفناش نبدّل مسار الصوت' : 'Could not switch audio track');
      }
      return false;
    } finally {
      _live.suppressStall(DateTime.now());
    }
  }

  /// Awaited subtitle switch; see [_switchAudioTrack].
  Future<bool> _switchSubtitleTrack(SubtitleTrack t) async {
    final r = current;
    _live.suppressStall(DateTime.now());
    try {
      await player.setSubtitleTrack(t);
      if (t.id == 'no') {
        _rememberTrack('s', off: true);
      } else if (t.id != 'auto' && !t.uri && !t.data) {
        _rememberTrack('s', language: t.language, title: t.title);
      }
      return true;
    } catch (_) {
      if (mounted && identical(r, current)) {
        _flash(S.of(context).ar ? 'معرفناش نبدّل الترجمة' : 'Could not switch subtitles');
      }
      return false;
    } finally {
      _live.suppressStall(DateTime.now());
    }
  }

  Future<void> _open(PlayRequest r, {bool reconnect = false}) async {
    final session = ++_session;
    // A pending seek target belongs to the previous title/stream.
    _clearPendingSeek();
    if (!reconnect) {
      _cancelReconnect();
      _userPaused = false;
      _live.start(DateTime.now());
    }
    if (r.kind != 'movie') {
      _movieCopies = const [];
    } else if (!_movieCopies.any((m) => m.id == r.id)) {
      try {
        final copies = app.catalog.movieCopies(r.id);
        _movieCopies = copies.length > 1 ? copies : const [];
      } catch (_) {
        _movieCopies = const [];
      }
    }
    _target = null;
    _scrobbling = false;
    _traktStopSent = false;
    _markedWatched = false;
    _ended = false;
    _autoplayCancelled = false;
    _stopNextCountdown();
    _tracksRestored = false;
    _ready = false;
    _naturalMs = 0;
    _lastPosMs = 0;
    _lastProcessedPosMs = 0;
    _lastPositionProcessMs = -1000;
    _autoSkipped = false;
    _introStartMs = r.seriesId == null ? null : int.tryParse(app.db.getKv(_markKey('intro_start', r)) ?? '');
    _introEndMs = r.seriesId == null ? null : int.tryParse(app.db.getKv(_markKey('intro', r)) ?? '');
    _creditsStartMs = null;
    _creditsLeftMs = r.seriesId == null ? null : int.tryParse(app.db.getKv(_markKey('credits_left', r)) ?? '');
    _chapters = const [];
    _vodError = null;
    // Remembered playback speed per series (or per movie).
    _speed = r.isLive ? 1.0 : (double.tryParse(app.db.getKv(_speedKey(r)) ?? '') ?? 1.0).clamp(0.5, 2.0).toDouble();
    _subDelay = 0;
    if (_showSkip || _showNext || _showCredits) {
      setState(() {
        _showSkip = false;
        _showNext = false;
        _showCredits = false;
      });
    }

    await _configured;
    if (session != _session || _closing) return;
    // Zap latency: never queue behind a superseded open. A dead channel's
    // open can sit in the 20s network timeout; session invalidation alone
    // left the new channel waiting behind it. Stop the in-flight open
    // (mpv aborts the load; media_kit open/stop are replace-style, as
    // multiview already relies on) and proceed immediately. The stale
    // operation's session checks stop it applying anything afterwards, and
    // the check-then-open below is synchronous, so a stale open can never
    // be issued after this one. Bounded wait: if stop itself stalls, the
    // new open still goes out and replaces whatever is loading.
    if (_nativeOpening) {
      try {
        await player.stop().timeout(const Duration(milliseconds: 1500));
      } catch (_) {}
      if (session != _session || _closing) return;
    }
    final operation = () async {
      if (session != _session || _closing) return;
    // Live favours a short buffer; on-demand favours a longer read-ahead.
      // The profile only depends on live vs VOD, so zapping live->live (or
      // episode->episode) skips re-applying the same properties.
      final cheapScaler = !r.isLive && (_pip || _lastWidth < 900);
      final bufferMode = BufferMode.parse(app.db.getKv(BufferMode.kvKey));
      final profileKey =
          '${r.isLive ? 'live' : (cheapScaler ? 'vod-small' : 'vod')}:${bufferMode.key}';
      try {
        final dynamic native = player.platform;
        if (_appliedProfileKey != profileKey) {
          final options = <String, String>{
            'stream-lavf-o': r.isLive
                ? 'reconnect=0,reconnect_streamed=0,reconnect_on_network_error=0'
                : 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5',
            ...bufferOptions(bufferMode, live: r.isLive),
            'scale': (r.isLive || cheapScaler) ? 'bilinear' : 'spline36',
            'cscale': (r.isLive || cheapScaler) ? 'bilinear' : 'spline36',
            'dscale': (r.isLive || cheapScaler) ? 'bilinear' : 'mitchell',
            // Live first frame waits on lavf probing (ffmpeg defaults probe
            // up to 5MB / 5s). 1MiB / 2s is conservative for TS while
            // cutting the probe tail on slow panels; VOD restores defaults.
            'demuxer-lavf-probesize': r.isLive ? '1048576' : '33554432',
            'demuxer-lavf-analyzeduration': r.isLive ? '2' : '0',
          };
          for (final option in options.entries) {
            if (session != _session || _closing) return;
            try {
              await native.setProperty(option.key, option.value);
            } catch (_) {}
          }
          _appliedProfileKey = profileKey;
          if (!r.isLive) _cheapScaler = cheapScaler;
        }
        // Resume: tell mpv where to start before opening, so it buffers at
        // the resume point instead of buffering from 0 and re-buffering
        // after a seek. 'none' resets it for live / from-the-start opens
        // (same property the preview player uses). Set on every open: the
        // value differs per title even when the profile above is cached.
        try {
          await native.setProperty(
            'start',
            !r.isLive && r.startMs > 0 ? (r.startMs / 1000).toStringAsFixed(3) : 'none',
          );
        } catch (_) {}
      } catch (_) {}
      if (session != _session || _closing) return;
      _nativeOpening = true;
      _nativeOpenSession = session;
      try {
        // A reconnect open must not un-pause a user who paused while it
        // was loading; fresh opens reset _userPaused above and play.
        await player.open(Media(r.url), play: !_userPaused);
      } finally {
        if (_nativeOpenSession == session) _nativeOpening = false;
      }
    }();
    _openQueue = operation.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    await operation;
    if (session != _session || _closing) return;
    if (!r.isLive && r.startMs > 0) {
      // The mpv 'start' property should already have landed near the resume
      // point (a keyframe may put it a few seconds early). Only if it
      // clearly didn't take do we fall back to the old wait-seek-play.
      bool nearResume() {
        final posMs = player.state.position.inMilliseconds;
        // Upper bound guards against a stale position from the previous title.
        return posMs >= r.startMs - 10000 && posMs <= r.startMs + 45000;
      }
      if (!nearResume() && player.state.duration == Duration.zero) {
        await player.stream.duration
            .firstWhere((d) => d > Duration.zero)
            .timeout(Duration(seconds: 25), onTimeout: () => Duration.zero);
      }
      if (session != _session || _closing) return;
      if (!nearResume()) {
        await player.seek(Duration(milliseconds: r.startMs));
        if (session != _session || _closing) return;
        if (!_userPaused) await player.play();
      }
    }
    if (session != _session || _closing) return;
    // The player keeps its rate from the last title, so set it every time:
    // 1x for live and for a title with no saved speed.
    final rate = r.isLive ? 1.0 : _speed;
    if (player.state.rate != rate) {
      try {
        await player.setRate(rate);
      } catch (_) {}
    }
    if (session != _session || _closing) return;
    _ready = true;
    if (_hideOnReady case final h? when h.forId == r.id) {
      _hideOnReady = null;
      app.progress.hide(h.key);
      app.bumpProgress();
    }
    if (!r.isLive) unawaited(_introFromChapters(session));
    if (r.isEpisode) {
      if (r.queue.isEmpty) unawaited(_findFollowingEpisodes(r, session));
      if (mounted) setState(() {});
    }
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
      _traktStopSent = false;
      _scrobbling = true;
    } else {
      if (!_scrobbling && action == 'pause') return;
      if (action == 'stop') {
        if (_traktStopSent) return;
        _traktStopSent = true;
      }
      _scrobbling = false;
    }
    unawaited(app.trakt.scrobble(action, t, progress ?? _percent()));
  }

  bool _wasPaused = false;
  int _videoKey = 0;

  /// Windows: the video texture can stop updating after pause -> play until
  /// the window is resized. Re-create the surface the same way a resize does.
  Future<void>? _surfaceRefresh;

  Future<void> _refreshVideoSurface() {
    final pending = _surfaceRefresh;
    if (pending != null) return pending;
    final future = _refreshVideoSurfaceOnce();
    _surfaceRefresh = future;
    future.whenComplete(() {
      if (identical(_surfaceRefresh, future)) _surfaceRefresh = null;
    }).ignore();
    return future;
  }

  Future<void> _refreshVideoSurfaceOnce() async {
    if (!_desktop) return;
    final session = _session;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (!mounted || _closing || session != _session) return;
    try {
      final w = player.state.width, h = player.state.height;
      if (w != null && h != null && w > 16 && h > 16) {
        final dynamic c = controller;
        await c.setSize(width: w - 2, height: h - 2);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await c.setSize(width: null, height: null);
      }
    } catch (_) {}
    if (mounted && !_closing && session == _session) setState(() => _videoKey++);
  }

  void _onPlaying(bool playing) {
    if (playing && _wasPaused && _ready) unawaited(_refreshVideoSurface());
    _wasPaused = !playing && _ready;
    if (mounted) {
      if (playing) {
        _poke();
      } else {
        _hideTimer?.cancel();
        _chromeUnmountTimer?.cancel();
        setState(() {
          _chrome = true;
          _chromeMounted = true;
        });
      }
    }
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

  late final bool _autoSkipPref = app.db.getKv('auto_skip_intro') == '1';

  void _onPosition(Duration d) {
    if (!mounted) return;
    final pos = d.inMilliseconds;
    // The pending seek landed: ±10s bases on the real position again.
    final pending = _pendingSeekTarget;
    if (pending != null && (pos - pending.inMilliseconds).abs() <= 1500) {
      _clearPendingSeek();
    }
    final prevRaw = _lastPosMs;
    _lastPosMs = pos;
    final rawDelta = pos - prevRaw;
    // Transitions bypass the throttle: seeks/jumps, live recovery, and
    // crossing a skip-intro / credits / up-next boundary.
    var transition = rawDelta < 0 || rawDelta > 2000 || (current.isLive && _live.recovering);
    if (!transition && current.isEpisode && _ready && !_ended) {
      // No allocation here: this runs per position emission.
      final introEnd = _introEndMs;
      final creditsAt = _creditsStartMs;
      final dur = player.state.duration.inMilliseconds;
      transition =
          (introEnd != null &&
              ((prevRaw < (_introStartMs ?? 0) && pos >= (_introStartMs ?? 0)) ||
                  (prevRaw < introEnd && pos >= introEnd))) ||
          (creditsAt != null && prevRaw < creditsAt && pos >= creditsAt) ||
          (dur > 0 && prevRaw < dur - 15000 && pos >= dur - 15000);
    }
    final nowMs = _positionClock.elapsedMilliseconds;
    if (!transition && nowMs - _lastPositionProcessMs < 250) return;
    _lastPositionProcessMs = nowMs;

    if (current.isLive) {
      final wasRecovering = _live.recovering;
      // DateTime allocated at most ~4x/s here, not per position emission.
      _live.onPosition(d, DateTime.now());
      if (wasRecovering != _live.recovering) setState(() {});
    }
    final prev = _lastProcessedPosMs;
    _lastProcessedPosMs = pos;
    if (!_ready || _ended || !current.isEpisode) return;

    final delta = pos - prev;
    if (delta >= 0 && delta < 2000) {
      _naturalMs += delta;
    } else if (_naturalMs >= 3000 &&
        prev < _introWindowMs &&
        delta >= 15000 &&
        delta <= 200000 &&
        current.seriesId != null) {
      // User manually jumped over the opening: learn it for this show.
      _learnIntro(prev, pos);
      _naturalMs = 0;
    } else {
      _naturalMs = 0;
    }

    final dur = player.state.duration.inMilliseconds;
    // Credits start marked by hand for this show: stored as time before the
    // end, since episode lengths differ. Chapter data (set later) wins.
    final left = _creditsLeftMs;
    if (_creditsStartMs == null && left != null && dur > left + 60000) {
      _creditsStartMs = dur - left;
    }
    final intro = _introEndMs;
    // Skip-intro only with known timing (chapter/learned). We no longer
    // guess "+85s" for the first five minutes: a wrong jump is worse
    // than no button, and manual jumps still teach the timing above.
    final skip = intro != null && pos > 3000 && isInsideIntro(pos, _introStartMs ?? 0, intro);
    final creditsAt = _creditsStartMs;
    final credits = creditsAt != null && pos >= creditsAt && dur > 0 && dur - pos > 3000;
    // Up-next: at the credits chapter when known, else the last 15s.
    final nextAt = creditsAt ?? (dur > 0 ? dur - 15000 : null);
    final next = current.queue.isNotEmpty && dur > 0 && nextAt != null &&
        pos >= nextAt && dur - pos > 0;
    if (skip && !_autoSkipped && _autoSkipPref) {
      _autoSkipped = true;
      _skipIntro();
      _flash(S.of(context).ar ? 'تم تخطي المقدمة' : 'Intro skipped');
      return;
    }
    if (skip != _showSkip || next != _showNext || credits != _showCredits) {
      final nextStarted = next && !_showNext;
      setState(() {
        _showSkip = skip;
        _showNext = next;
        _showCredits = credits;
      });
      if (nextStarted) {
        _startNextCountdown();
      } else if (!next) {
        _stopNextCountdown();
      }
    }
  }

  /// Netflix-style: when the credits (or the last 15 s) start, the up-next
  /// card counts down 3 seconds and the next episode plays. The count holds
  /// while paused or while a panel is open, and Cancel stops it.
  static const upNextSeconds = 3;
  Timer? _nextTimer;
  final ValueNotifier<int> _nextCount = ValueNotifier(upNextSeconds);

  void _startNextCountdown() {
    _nextTimer?.cancel();
    if (_autoplayCancelled || current.queue.isEmpty) return;
    _nextCount.value = upNextSeconds;
    _nextTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _closing || _autoplayCancelled || !_showNext) {
        t.cancel();
        return;
      }
      if (!player.state.playing || _anyPanel) return; // hold
      final left = _nextCount.value - 1;
      _nextCount.value = left;
      if (left <= 0) {
        t.cancel();
        _playNext();
      }
    });
  }

  void _stopNextCountdown() {
    _nextTimer?.cancel();
    _nextTimer = null;
    _nextCount.value = upNextSeconds;
  }

  /// Intro and credits marks are kept per season: openings often change
  /// between seasons, and a whole-show mark would skip real scenes.
  String _markKey(String base, PlayRequest r) =>
      r.season == null ? '$base:${r.seriesId}' : '$base:${r.seriesId}:s${r.season}';

  void _learnIntro(int startMs, int endMs) {
    final sid = current.seriesId;
    if (sid == null || endMs <= startMs) return;
    _introStartMs = startMs;
    _introEndMs = endMs;
    app.db.setKv(_markKey('intro_start', current), '$startMs');
    app.db.setKv(_markKey('intro', current), '$endMs');
  }

  /// Manual intro / credits marks for this show (Picture & sound panel),
  /// for releases without chapters. They apply to every episode of the season.
  void _markIntro({required bool start}) {
    final sid = current.seriesId;
    if (sid == null) return;
    final pos = player.state.position.inMilliseconds;
    final ar = S.of(context).ar;
    if (start) {
      _introStartMs = pos;
      app.db.setKv(_markKey('intro_start', current), '$pos');
      if (_introEndMs != null && _introEndMs! <= pos) {
        _introEndMs = null;
        app.db.setKv(_markKey('intro', current), null);
      }
      _flash(ar ? 'اتحددت بداية المقدمة' : 'Intro start set');
    } else {
      final from = _introStartMs ?? 0;
      if (pos <= from) {
        _flash(ar ? 'نهاية المقدمة لازم تبقى بعد بدايتها' : 'Intro end must come after its start');
        return;
      }
      _introStartMs = from;
      _introEndMs = pos;
      app.db.setKv(_markKey('intro_start', current), '$from');
      app.db.setKv(_markKey('intro', current), '$pos');
      _flash(ar ? 'اتحددت نهاية المقدمة لكل حلقات الموسم ده' : 'Intro end set for every episode this season');
    }
    setState(() {});
  }

  void _markCredits() {
    final sid = current.seriesId;
    final dur = player.state.duration.inMilliseconds;
    final pos = player.state.position.inMilliseconds;
    if (sid == null || dur <= 0 || pos >= dur) return;
    _creditsLeftMs = dur - pos;
    _creditsStartMs = pos;
    app.db.setKv(_markKey('credits_left', current), '${dur - pos}');
    _flash(S.of(context).ar ? 'اتحددت بداية التتر' : 'Credits start set');
    setState(() {});
  }

  void _clearMarks() {
    final sid = current.seriesId;
    if (sid == null) return;
    for (final b in ['intro_start', 'intro', 'credits_left']) {
      app.db.setKv(_markKey(b, current), null);
      app.db.setKv('$b:$sid', null); // marks saved per show by older versions
    }
    _introStartMs = null;
    _introEndMs = null;
    _creditsLeftMs = null;
    _creditsStartMs = null;
    _flash(S.of(context).ar ? 'اتمسح تحديد المقدمة والتتر' : 'Intro and credits marks cleared');
    setState(() {});
  }

  Future<void> _skipIntro() async {
    final target = _introEndMs;
    if (target == null) return; // known timing only, never a guessed jump
    _naturalMs = 0;
    await _seekTo(Duration(milliseconds: target));
  }

  /// Skip the closing credits: straight to the next episode when queued,
  /// otherwise to the very end (which triggers the finished state).
  void _skipCredits() {
    if (current.queue.isNotEmpty) {
      _playNext();
    } else {
      final dur = player.state.duration;
      if (dur > Duration.zero) unawaited(_seekTo(dur - const Duration(milliseconds: 500)));
    }
  }

  /// Many MKV releases mark the opening with chapters ("Intro", "Opening",
  /// "OP"...). If present, use the end of that chapter as the intro end.
  Future<void> _introFromChapters(int session) async {
    try {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (session != _session || _closing) return;
      final dynamic native = player.platform;
      final count = int.tryParse('${await native.getProperty('chapter-list/count')}') ?? 0;
      if (count < 1) return;
      final chapters = <({int startMs, String title})>[];
      final durSec = player.state.duration.inMilliseconds / 1000;
      for (var i = 0; i < count; i++) {
        final title = '${await native.getProperty('chapter-list/$i/title')}';
        final start = double.tryParse('${await native.getProperty('chapter-list/$i/time')}');
        if (start == null || start < 0) continue;
        chapters.add((startMs: (start * 1000).round(), title: title.trim()));
        if (session != _session || _closing) return;
        // Pure classifier: credits only near the end (second half and
        // within max(600s, 25% of runtime)), intro only in the first
        // 15 minutes — a mid-episode "Ending" chapter is neither.
        final kind = classifyChapter(title, startSec: start, durationSec: durSec);
        if (kind == ChapterKind.intro && i < count - 1) {
          final next = double.tryParse('${await native.getProperty('chapter-list/${i + 1}/time')}');
          if (next == null || next <= start || next > 15 * 60) continue;
          // Chapter data applies to this file and takes precedence over learned timings.
          _introStartMs = (start * 1000).round();
          _introEndMs = (next * 1000).round();
        } else if (kind == ChapterKind.credits) {
          // A credits/ending chapter near the end: enables Skip credits
          // and brings the up-next card up as credits start.
          _creditsStartMs = (start * 1000).round();
        }
      }
      if (session == _session && !_closing && chapters.isNotEmpty && mounted) {
        setState(() => _chapters = chapters);
      }
    } catch (_) {}
  }

  // --------------------------------------------------------------- progress

  /// Persists the current position synchronously (SQLite), so closing the
  /// player or the app at any moment keeps your place.
  /// [notify] refreshes the pages behind the player; the 10-second autosave
  /// skips it so home / details never rebuild while video is playing.
  void _save({bool forceWatched = false, bool notify = true, bool autosave = false}) {
    final r = current;
    if (r.isLive || !_ready || (_ended && !forceWatched)) return;
    // The periodic autosave is only a checkpoint: pausing already saves
    // (see _onPlaying), so skip the SQLite write while paused or when the
    // position hasn't moved since the last save. Explicit saves (pause,
    // seek, close, lifecycle) always go through.
    if (autosave && !player.state.playing) return;
    final pos = player.state.position.inMilliseconds;
    final dur = player.state.duration.inMilliseconds;
    if (dur <= 0 || (pos < 5000 && !forceWatched)) return;

    final watched = forceWatched || ProgressRepo.isFinished(pos, dur, creditsAtMs: _creditsStartMs);
    final key = r.isEpisode ? episodeKey(r.id) : movieKey(r.id);
    if (autosave && key == _lastSavedKey && pos == _lastSavedPosMs) return;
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
      // The real position, even when finished: a rewatch or an accidental
      // skip to the end can still return to it.
      positionMs: pos,
      durationMs: dur,
      watched: watched,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    _lastSavedKey = key;
    _lastSavedPosMs = pos;

    if (watched && !_markedWatched) {
      _markedWatched = true;
      _queueNext();
    }
    if (notify) app.bumpProgress();
  }

  Future<void> _findFollowingEpisodes(PlayRequest request, int session) async {
    final sid = request.seriesId;
    if (sid == null) return;
    try {
      final show = app.catalog.item(MediaKind.series, sid) ??
          MediaItem(kind: MediaKind.series, id: sid, name: request.title,
              image: request.image, tmdb: request.tmdb, year: request.year);
      final details = await app.catalog.details(
        'series:$sid',
        () => app.api.seriesInfo(sid),
        maxAge: Duration.zero,
        cacheUsable: (data) => parseEpisodes(data).isNotEmpty,
      );
      if (!mounted || _closing || session != _session) return;
      final episodes = parseEpisodes(details);
      final index = episodes.indexWhere((episode) => episode.id == request.id);
      if (index < 0 || index == episodes.length - 1) return;
      final updated = episodeRequestAt(show, details, episodes, index);
      setState(() => current = current.copyWith(queue: updated.queue));
      if (_markedWatched) _queueNext();
    } catch (_) {
      // Keep playing when the provider cannot refresh the episode list.
    }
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
    if (!mounted || !_ready || _closing) return;
    if (current.isLive) {
      _liveFailure();
      return;
    }
    if (_ended) return;
    _ended = true;
    _save(forceWatched: true);
    _scrobble('stop', progress: 100);
    if (current.queue.isNotEmpty && !_autoplayCancelled) {
      _playNext();
    } else if (current.isEpisode) {
      if (_pip) unawaited(_exitPip());
      setState(() {
        _showNext = false;
        _showSkip = false;
        _showCredits = false;
        _chrome = true;
        _episodesOpen = false;
        _panel = false;
      });
      // Finished the last available episode: offer to rate the show.
      if (current.queue.isEmpty) unawaited(_askTraktRating(show: true));
    } else {
      unawaited(_askTraktRating(show: false).whenComplete(() {
        if (mounted) Navigator.of(context).maybePop();
      }));
    }
  }

  /// After finishing a movie (or a show's last episode), offer a 10-star
  /// Trakt rating when Trakt is connected.
  Future<void> _askTraktRating({required bool show}) async {
    if (!app.trakt.connected || !mounted) return;
    final r = current;
    if (_fullscreen) await _toggleFullscreen(false);
    if (!mounted) return;
    final rating = await showRatingDialog(context, r.title);
    if (rating == null) return;
    unawaited(app.trakt.rate(show: show, tmdb: r.tmdb, title: r.title, year: r.year, rating: rating));
  }

  void _togglePlayback() {
    if (_ended) return;
    // Remember user pauses so a paused live channel is never "reconnected":
    // pausing cancels any pending reconnect outright, resuming restarts
    // the stall clock so a still-dead stream is detected afresh.
    _userPaused = player.state.playing;
    if (_userPaused) {
      _cancelReconnect();
    } else {
      _live.resumed(DateTime.now());
    }
    _showFeedback(_Feedback(
      icon: _userPaused ? Icons.pause_rounded : Icons.play_arrow_rounded,
      align: Alignment.center,
    ));
    unawaited(player.playOrPause());
  }

  /// Sleep timer: pause playback after [minutes] (0 turns it off).
  void _setSleepTimer(int minutes) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    setState(() => _sleepMinutes = minutes);
    if (minutes <= 0) return;
    _sleepTimer = Timer(Duration(minutes: minutes), () {
      _sleepMinutes = 0;
      if (!mounted || _closing || !player.state.playing) return;
      _userPaused = true;
      _cancelReconnect();
      unawaited(player.pause());
      _poke();
      _flash(S.of(context).ar ? 'مؤقت النوم وقّف التشغيل' : 'Sleep timer paused playback');
    });
    _flash(S.of(context).ar
        ? 'هيقف التشغيل بعد $minutes دقيقة'
        : 'Playback pauses in $minutes min');
  }

  Future<void> _copyStreamUrl() async {
    await Clipboard.setData(ClipboardData(text: current.url));
    if (mounted) {
      _flash(S.of(context).ar ? 'اتنسخ رابط الستريم' : 'Stream URL copied');
    }
  }

  void _showFeedback(_Feedback f, {Duration hold = const Duration(milliseconds: 650)}) {
    _feedbackTimer?.cancel();
    _feedback.value = f;
    _feedbackTimer = Timer(hold, () => _feedback.value = null);
  }

  /// Double-tap seek with an accumulating label (+10s, +20s, +30s...).
  void _doubleTapSeek(int dir) {
    if (current.isLive || _ended) return;
    if (_seekAccum == 0 || _seekAccum.sign != dir) _seekAccum = 0;
    _seekAccum += dir * 10;
    _seekBy(dir * 10);
    _showFeedback(
      _Feedback(
        icon: dir > 0 ? Icons.forward_10_rounded : Icons.replay_10_rounded,
        label: '${_seekAccum > 0 ? '+' : ''}${_seekAccum}s',
        align: dir > 0 ? const Alignment(0.62, 0) : const Alignment(-0.62, 0),
        ripple: true,
      ),
      hold: const Duration(milliseconds: 800),
    );
    _seekAccumTimer?.cancel();
    _seekAccumTimer = Timer(const Duration(milliseconds: 900), () => _seekAccum = 0);
    _poke();
  }

  void _replayEpisode() {
    if (!_ended || _closing) return;
    setState(() => current = current.copyWith(startMs: 0));
    unawaited(_open(current));
  }

  void _playNext() {
    if (!_ready || _closing || current.queue.isEmpty) return;
    if (!_ended) {
      _save();
      _scrobble('stop');
    }
    final next = current.queue.first;
    final saved = app.progress.get(episodeKey(next.id));
    final start = (saved != null && !saved.watched && !saved.queued) ? saved.positionMs : 0;
    setState(() {
      current = next.copyWith(startMs: start, queue: current.queue.sublist(1));
      _episodesOpen = false;
      _panel = false;
    });
    _nowPlaying.notifyItemChanged();
    _open(current);
  }

  @override
  void dispose() {
    _closing = true;
    _nextTimer?.cancel();
    _nextCount.dispose();
    if (_desktop) windowManager.removeListener(this);
    if (_fullscreen && _mobile) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    } else if (_fullscreen && _desktop) {
      try {
        if (_fakeFullscreen) {
          unawaited(MacBridge.restoreTitleBar());
        } else {
          windowManager.setFullScreen(false).then((_) {
            if (_wasMaximized) windowManager.maximize();
          });
        }
      } catch (_) {}
    }
    if (_pip) _exitPip();
    _zapTimer?.cancel();
    _sleepTimer?.cancel();
    _reconnectTimer?.cancel();
    _watchdog?.cancel();
    _saveTimer?.cancel();
    _toastTimer?.cancel();
    _feedbackTimer?.cancel();
    _seekAccumTimer?.cancel();
    _pendingSeekTimer?.cancel();
    _zapBannerTimer?.cancel();
    _digitTimer?.cancel();
    _channelSearchCtrl.dispose();
    _channelSearchFocus.dispose();
    _feedback.dispose();
    _statsTimer?.cancel();
    _countdownTimer?.cancel();
    _scrubHover.dispose();
    _scrubDrag.dispose();
    _seekFocus.dispose();
    _stats.dispose();
    _reconnectInSec.dispose();
    _hideTimer?.cancel();
    _chromeUnmountTimer?.cancel();
    _tracksTick.dispose();
    _volumeListenable.dispose();
    _episodeScroll.dispose();
    _epgTimer?.cancel();
    _save();
    _scrobble('stop');
    for (final s in _subs) {
      s.cancel();
    }
    _lifecycle.dispose();
    _nowPlaying.dispose();
    _seekPreview.dispose();
    // Let any in-flight native open finish before disposing its video resources.
    unawaited(() async {
      await _configured;
      // A superseded open may still be in flight beside the latest one;
      // stop aborts it so dispose doesn't race a loading demuxer.
      if (_nativeOpening) {
        try {
          await player.stop().timeout(const Duration(milliseconds: 1500));
        } catch (_) {}
      }
      await _openQueue;
      await _surfaceRefresh;
      await player.dispose();
    }());
    app.playbackFinished();
    super.dispose();
  }

  // ------------------------------------------------------ live: EPG + zapping

  List<EpgEntry> _epg = const [];
  Timer? _epgTimer;

  Future<void> _loadEpg(PlayRequest r) async {
    _epgTimer?.cancel();
    _epg = const [];
    if (!r.isLive) return;
    Future<void> fetch({bool force = false}) async {
      try {
        // Cached per channel for 5 minutes in the API layer, so zapping
        // back and forth doesn't refetch; the periodic refresh forces.
        final e = await app.api.shortEpg(r.id, force: force);
        if (mounted && current.id == r.id) setState(() => _epg = e);
      } catch (_) {}
    }
    await fetch();
    _epgTimer = Timer.periodic(const Duration(minutes: 5), (_) => fetch(force: true));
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
    _previousChannel = r;
    _triedVariants.clear();
    _cancelReconnect();
    _live.start(DateTime.now());
    setState(() => current = next);
    _nowPlaying.notifyItemChanged();
    _showZapBanner();
    // Invalidate the old session immediately, then open only the last channel
    // when several navigation keys arrive together.
    _session++;
    _zapTimer?.cancel();
    // 180ms debounce kept deliberately (not 120): with stop-and-replace
    // opens the worst case is gone, and a shorter window would open more
    // intermediate channels while scrolling — provider connection churn
    // that can get the final stream refused on 1-connection accounts.
    _zapTimer = Timer(const Duration(milliseconds: 180), () {
      if (!_closing && identical(current, next)) unawaited(_open(next));
    });
  }

  /// UHF/TiviMate-style channel banner on every zap: shows even when the
  /// chrome is hidden, fades on its own after a few seconds.
  void _showZapBanner() {
    _zapBannerTimer?.cancel();
    if (mounted) setState(() => _zapBanner = true);
    _zapBannerTimer = Timer(const Duration(milliseconds: 3500), () {
      if (mounted) setState(() => _zapBanner = false);
    });
  }

  MediaItem? get _currentChannelItem {
    final list = current.channels;
    if (list.isEmpty) return null;
    final i = current.channelIndex;
    if (i >= 0 && i < list.length && list[i].id == current.id) return list[i];
    for (final m in list) {
      if (m.id == current.id) return m;
    }
    return null;
  }

  int get _currentChannelNumber =>
      _currentChannelItem?.channelNum ?? (current.channelIndex + 1);

  // ------------------------------------------------------ digit-entry zap

  void _digitKey(String d) {
    if (!current.isLive || _channelSearchFocus.hasFocus) return;
    if (_digitEntry.length >= 5) return;
    setState(() => _digitEntry += d);
    _digitTimer?.cancel();
    _digitTimer = Timer(const Duration(milliseconds: 1200), _commitDigitEntry);
  }

  void _commitDigitEntry() {
    final entry = _digitEntry;
    if (entry.isEmpty) return;
    setState(() => _digitEntry = '');
    final n = int.tryParse(entry);
    final list = current.channels;
    if (n == null || list.isEmpty) return;
    var idx = list.indexWhere((m) => m.channelNum == n);
    if (idx < 0 && n >= 1 && n <= list.length) idx = n - 1;
    if (idx < 0) {
      _flash(S.of(context).ar ? 'مفيش قناة برقم $n هنا' : 'No channel $n in this list');
      return;
    }
    if (list[idx].id != current.id) _zapTo(idx);
  }

  // ------------------------------------------------- channel drawer data

  /// One batched now-programme query for the whole drawer list, cached per
  /// minute. Reads the EPG cache only; a bounded ensure() fills gaps.
  void _loadDrawerEpg() {
    final list = current.channels;
    if (list.isEmpty) return;
    final minute = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    if (minute == _drawerEpgMinute && _drawerNow.isNotEmpty) return;
    _drawerEpgMinute = minute;
    void readCache() {
      final now = DateTime.now().millisecondsSinceEpoch;
      final map = <int, EpgProgram>{};
      final ids = [for (final m in list) m.id];
      for (var i = 0; i < ids.length; i += 400) {
        final chunk = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
        try {
          final rows = app.epg.db.raw.select(
            'SELECT * FROM epg WHERE stream_id IN (${List.filled(chunk.length, '?').join(',')}) '
            'AND stop > ? AND start <= ? ORDER BY start',
            [...chunk, now, now],
          );
          for (final r in rows) {
            map[r['stream_id'] as int] = EpgProgram(
              r['stream_id'] as int,
              DateTime.fromMillisecondsSinceEpoch(r['start'] as int),
              DateTime.fromMillisecondsSinceEpoch(r['stop'] as int),
              r['title'] as String,
              r['descr'] as String?,
            );
          }
        } catch (_) {}
      }
      if (mounted) setState(() => _drawerNow = map);
    }

    readCache();
    // Fill cache gaps for a bounded slice (the head of the list), then re-read.
    final head = [for (final m in list.take(100)) m.id];
    unawaited(app.epg.ensure(app.api, head).then((_) {
      if (mounted && _channelsOpen) readCache();
    }).catchError((_) {}));
  }

  void _openChannels() {
    setState(() {
      _channelsOpen = !_channelsOpen;
      _panel = false;
      _tracksOpen = false;
      _episodesOpen = false;
    });
    if (_channelsOpen) {
      _favChannelIds = app.catalog.favoriteIds(MediaKind.live);
      _loadDrawerEpg();
    }
  }

  // ------------------------------------------------------------ fullscreen

  bool _fullscreen = false;
  bool _fullscreenChanging = false;
  bool _wasMaximized = false;
  bool _fakeFullscreen = false;
  static bool get _desktop => Platform.isWindows || Platform.isMacOS;
  static bool get _mobile => Platform.isAndroid || Platform.isIOS;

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
        MacBridge.setTitleBarHidden(true);
        await windowManager.setAlwaysOnTop(true);
        final w = double.tryParse(app.db.getKv('pip_w') ?? '') ?? 512;
        await windowManager.setSize(Size(w, w * 9 / 16));
        await windowManager.setAlignment(Alignment.bottomRight);
        try {
          await windowManager.setAspectRatio(16 / 9);
        } catch (_) {}
        _pip = true;
        _panel = false;
        unawaited(_syncScaler());
      } else {
        await _exitPip();
      }
    } catch (_) {}
    if (mounted) setState(() {});
  }

  /// Grow / shrink the mini player, keeping 16:9 and its bottom-right corner.
  Future<void> _pipResize(double step) async {
    if (!_pip || _pipResizing) return;
    _pipResizing = true;
    try {
      final b = await windowManager.getBounds();
      final w = (b.width + step).clamp(320.0, 1280.0);
      final h = w * 9 / 16;
      await windowManager.setBounds(Rect.fromLTWH(b.right - w, b.bottom - h, w, h));
      app.db.setKv('pip_w', w.round().toString());
    } catch (_) {
    } finally {
      _pipResizing = false;
    }
  }

  bool _pipResizing = false;

  Future<void> _exitPip() async {
    _pip = false;
    // Restored bounds may still be small; _lastWidth updates on rebuild and
    // the build hook re-syncs, this covers the common full-size restore now.
    _lastWidth = _savedBounds?.width ?? double.infinity;
    unawaited(_syncScaler());
    try {
      try {
        final b = await windowManager.getBounds();
        app.db.setKv('pip_w', b.width.round().toString());
        await windowManager.setAspectRatio(0);
      } catch (_) {}
      await windowManager.setAlwaysOnTop(false);
      await MacBridge.restoreTitleBar();
      await windowManager.setMinimumSize(const Size(720, 480));
      final b = _savedBounds;
      if (b != null) await windowManager.setBounds(b);
    } catch (_) {}
  }

  Widget _pipOverlay() {
    Widget btn(IconData i, VoidCallback f, {double size = 20}) => IconButton(
          onPressed: f,
          iconSize: size,
          style: IconButton.styleFrom(backgroundColor: const Color(0x99000000), minimumSize: const Size(TouchTarget.min, TouchTarget.min)),
          icon: Icon(macIcon(i), color: kOnMedia),
        );
    return Listener(
      onPointerSignal: (e) {
        if (e is PointerScrollEvent) _pipResize(e.scrollDelta.dy < 0 ? 64 : -64);
      },
      child: MouseRegion(
      cursor: _pipHover ? SystemMouseCursors.basic : SystemMouseCursors.none,
      onEnter: (_) => setState(() => _pipHover = true),
      onExit: (_) => setState(() => _pipHover = false),
      child: Stack(children: [
        // Drag the mini window anywhere.
        const Positioned.fill(child: DragToMoveArea(child: SizedBox.expand())),
        // Always-visible thin progress line (Netflix mobile style).
        if (!current.isLive)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: StreamBuilder<int>(
              stream: player.stream.position.map((d) => d.inSeconds).distinct(),
              initialData: player.state.position.inSeconds,
              builder: (_, snap) {
                final d = player.state.duration.inMilliseconds;
                final v = d <= 0 ? 0.0 : (((snap.data ?? 0) * 1000) / d).clamp(0.0, 1.0);
                return LinearProgressIndicator(value: v, minHeight: 3, color: kAccent, backgroundColor: const Color(0x33FFFFFF));
              },
            ),
          ),
        AnimatedOpacity(
          opacity: _pipHover ? 1 : 0,
          duration: const Duration(milliseconds: 160),
          child: Stack(children: [
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x99000000), Color(0x00000000), Color(0x99000000)],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 10,
              top: 10,
              right: 190,
              child: Text(current.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kOnMedia, fontWeight: FontWeight.w700, fontSize: 13)),
            ),
            Positioned(
              top: 4,
              right: 4,
              child: Row(children: [
                btn(Icons.remove_rounded, () => _pipResize(-128), size: 17),
                const SizedBox(width: 4),
                btn(Icons.add_rounded, () => _pipResize(128), size: 17),
                const SizedBox(width: 4),
                btn(Icons.open_in_full_rounded, _togglePip, size: 17),
                const SizedBox(width: 4),
                btn(Icons.close_rounded, () async {
                  await _exitPip();
                  if (mounted) Navigator.of(context).maybePop();
                }, size: 17),
              ]),
            ),
            Center(
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (!current.isLive) btn(Icons.replay_10_rounded, () => _seekBy(-10), size: 24),
                const SizedBox(width: 10),
                StreamBuilder<bool>(
                  stream: player.stream.playing,
                  initialData: player.state.playing,
                  builder: (_, snap) => btn(
                    (snap.data ?? false) ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    _togglePlayback,
                    size: 36,
                  ),
                ),
                const SizedBox(width: 10),
                if (!current.isLive) btn(Icons.forward_10_rounded, () => _seekBy(10), size: 24),
              ]),
            ),
            if (!current.isLive)
              Positioned(
                left: 12,
                bottom: 10,
                child: StreamBuilder<int>(
                  stream: player.stream.position.map((d) => d.inSeconds).distinct(),
                  initialData: player.state.position.inSeconds,
                  builder: (_, snap) {
                    final rem = player.state.duration - Duration(seconds: snap.data ?? 0);
                    return Text('-${fmtClock(rem.isNegative ? 0 : rem.inMilliseconds)}',
                        style: const TextStyle(color: kOnMedia, fontSize: 12, fontWeight: FontWeight.w700));
                  },
                ),
              ),
            if (current.isEpisode && current.queue.isNotEmpty)
              Positioned(bottom: 6, right: 6, child: btn(Icons.skip_next_rounded, _playNext)),
            if (current.isLive && current.channels.length > 1) ...[
              Positioned(bottom: 6, left: 6, child: btn(Icons.keyboard_arrow_up_rounded, () => _zap(-1))),
              Positioned(bottom: 6, left: 54, child: btn(Icons.keyboard_arrow_down_rounded, () => _zap(1))),
            ],
          ]),
        ),
      ]),
    ),
    );
  }

  Future<void> _toggleFullscreen([bool? value]) async {
    if (_fullscreenChanging) return;
    if (_mobile) {
      final next = value ?? !_fullscreen;
      await SystemChrome.setPreferredOrientations(next
          ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
          : DeviceOrientation.values);
      await SystemChrome.setEnabledSystemUIMode(next ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge);
      if (mounted) setState(() => _fullscreen = next);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_syncScaler());
      });
      return;
    }
    if (!_desktop) return;
    _fullscreenChanging = true;
    try {
      final currentState = await windowManager.isFullScreen() || _fakeFullscreen;
      final next = value ?? !currentState;
      if (next) {
        _wasMaximized = await windowManager.isMaximized();
        if (_wasMaximized) await windowManager.unmaximize();
        await windowManager.setFullScreen(true);
        // macOS animates into full screen and reports it only once the
        // animation starts, so wait rather than read it straight away
        // (reading early used to fall into the borderless fallback on top
        // of the real full screen, which then couldn't be left).
        if (!await waitForWindowState(windowManager.isFullScreen, true)) {
          if (Platform.isMacOS) throw StateError('full screen did not start');
          // Windows fallback: borderless + maximized covers everything but the taskbar.
          await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
          MacBridge.setTitleBarHidden(true);
          await windowManager.maximize();
          _fakeFullscreen = true;
        }
      } else {
        if (_fakeFullscreen) {
          _fakeFullscreen = false;
          await MacBridge.restoreTitleBar();
          if (!_wasMaximized) await windowManager.unmaximize();
        } else {
          await windowManager.setFullScreen(false);
          await waitForWindowState(windowManager.isFullScreen, false);
        }
        if (_wasMaximized) await windowManager.maximize();
      }
      final actual = await windowManager.isFullScreen() || _fakeFullscreen;
      if (!mounted) {
        if (actual) await windowManager.setFullScreen(false);
        return;
      }
      setState(() => _fullscreen = actual);
      // Fullscreen is full-size (spline36); leaving it may land in a small
      // window. Width settles after the resize, so sync post-frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_syncScaler());
      });
    } catch (_) {
      if (mounted) {
        final s = S.of(context);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
          content: Text(s.ar ? 'تعذّر تغيير وضع ملء الشاشة' : 'Could not change fullscreen mode'),
        ));
      }
    } finally {
      _fullscreenChanging = false;
    }
  }

  @override
  void onWindowEnterFullScreen() {
    if (!mounted || _pip || _fullscreen) return;
    setState(() => _fullscreen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncScaler());
    });
  }

  @override
  void onWindowLeaveFullScreen() {
    if (!mounted || _fakeFullscreen || !_fullscreen) return;
    setState(() => _fullscreen = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncScaler());
    });
  }

  int _seekGeneration = 0;
  // Target of the last seek that playback hasn't reached yet. Rapid ±10s
  // presses base on this instead of the (stale) player position, so three
  // quick presses move 30s, not 10s three times. Cleared when position
  // lands on it, on a fresh open, or after a short expiry (seek failed /
  // clamped at the end, where position never quite reaches the target).
  Duration? _pendingSeekTarget;
  Timer? _pendingSeekTimer;

  void _clearPendingSeek() {
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = null;
    _pendingSeekTarget = null;
  }

  Future<void> _seekTo(Duration target) async {
    final generation = ++_seekGeneration;
    final session = _session;
    final wasPlaying = player.state.playing;
    _pendingSeekTarget = target;
    _pendingSeekTimer?.cancel();
    _pendingSeekTimer = Timer(const Duration(seconds: 2), () {
      if (generation == _seekGeneration) _pendingSeekTarget = null;
    });
    await player.seek(target);
    if (wasPlaying && mounted && !_closing && session == _session && generation == _seekGeneration) {
      await _refreshVideoSurface();
    }
  }

  void _seekBy(int seconds) {
    // Live has no seekable timeline: J/L and friends must not seek the
    // live stream (arrows zap instead, handled by the caller).
    if (_ended || current.isLive) return;
    final d = player.state.duration;
    var target = (_pendingSeekTarget ?? player.state.position) + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (d > Duration.zero && target > d) target = d;
    unawaited(_seekTo(target));
  }

  Map<ShortcutActivator, VoidCallback> get _keys => {
        const SingleActivator(LogicalKeyboardKey.space): _togglePlayback,
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause): _togglePlayback,
        const SingleActivator(LogicalKeyboardKey.mediaTrackNext): () => current.isLive ? _zap(1) : _playNext(),
        const SingleActivator(LogicalKeyboardKey.mediaTrackPrevious): () => current.isLive ? _zap(-1) : _seekBy(-10),
        const SingleActivator(LogicalKeyboardKey.keyK): _togglePlayback,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => current.isLive ? _zap(-1) : _seekBy(-10),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => current.isLive ? _zap(1) : _seekBy(10),
        const SingleActivator(LogicalKeyboardKey.keyJ): () => _seekBy(-10),
        const SingleActivator(LogicalKeyboardKey.keyL): () => _seekBy(10),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => _setVolume(_volume + 5),
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => _setVolume(_volume - 5),
        const SingleActivator(LogicalKeyboardKey.keyF): () => _toggleFullscreen(),
        // Windows' usual full-screen key. (On Mac, Ctrl+Cmd+F is the View
        // menu's own and the window listener follows it.)
        const SingleActivator(LogicalKeyboardKey.f11): () => _toggleFullscreen(),
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_digitEntry.isNotEmpty) {
            _digitTimer?.cancel();
            setState(() => _digitEntry = '');
          } else if (_anyPanel) {
            _onSurfaceTap();
            _poke();
          } else if (_fullscreen) {
            _toggleFullscreen(false);
          } else {
            Navigator.of(context).maybePop();
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyB): () => _setBrightness(_brightness + 5),
        const SingleActivator(LogicalKeyboardKey.keyB, shift: true): () => _setBrightness(_brightness - 5),
        const SingleActivator(LogicalKeyboardKey.keyM): _toggleMute,
        const SingleActivator(LogicalKeyboardKey.keyN): () => _playNext(),
        const SingleActivator(LogicalKeyboardKey.keyP): () => _togglePip(),
        const SingleActivator(LogicalKeyboardKey.keyZ): () => _cycleFit(),
        const SingleActivator(LogicalKeyboardKey.backspace): () {
          if (_digitEntry.isNotEmpty) {
            setState(() => _digitEntry = _digitEntry.substring(0, _digitEntry.length - 1));
            _digitTimer?.cancel();
            if (_digitEntry.isNotEmpty) {
              _digitTimer = Timer(const Duration(milliseconds: 1200), _commitDigitEntry);
            }
          } else if (!_channelSearchFocus.hasFocus) {
            _recallChannel();
          }
        },
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (_digitEntry.isNotEmpty) {
            _digitTimer?.cancel();
            _commitDigitEntry();
          }
        },
        for (var d = 0; d <= 9; d++) ...{
          SingleActivator(_digitKeys[d]): () => _digitKey('$d'),
          SingleActivator(_numpadKeys[d]): () => _digitKey('$d'),
        },
        const SingleActivator(LogicalKeyboardKey.keyC): () {
          if (current.isLive && !_channelSearchFocus.hasFocus) _openChannels();
        },
        const SingleActivator(LogicalKeyboardKey.pageUp): () => _zap(-1),
        const SingleActivator(LogicalKeyboardKey.pageDown): () => _zap(1),
        const SingleActivator(LogicalKeyboardKey.channelUp): () => _zap(-1),
        const SingleActivator(LogicalKeyboardKey.channelDown): () => _zap(1),
        const SingleActivator(LogicalKeyboardKey.keyI): _toggleStats,
        const SingleActivator(LogicalKeyboardKey.keyS): () {
          if (_showSkip) {
            _skipIntro();
          } else if (_showCredits) {
            _skipCredits();
          }
        },
      };

  /// True when the primary focus sits inside a widget matching [test]
  /// (the focused control's own Focus node is a descendant of it).
  bool _primaryFocusWithin(bool Function(Widget widget) test) {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    var found = false;
    context.visitAncestorElements((element) {
      if (test(element.widget)) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  /// Player shortcuts, with fall-through: CallbackShortcuts consumed every
  /// bound key even when the callback did nothing, so typing in the
  /// channel search toggled pause/fullscreen/mute, Enter never reached a
  /// focused button, and space/arrows hijacked focused buttons and
  /// sliders. Returning [KeyEventResult.ignored] here lets the key reach
  /// the focused control (or default focus traversal) instead. See
  /// [playerShortcutFallsThrough] for the exact rules.
  KeyEventResult _onPlayerKeyEvent(FocusNode node, KeyEvent event) {
    _poke();
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final fallsThrough = playerShortcutFallsThrough(
      escape: key == LogicalKeyboardKey.escape,
      enter: key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter,
      spaceOrArrow: key == LogicalKeyboardKey.space ||
          key == LogicalKeyboardKey.arrowLeft ||
          key == LogicalKeyboardKey.arrowRight ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown,
      textEditingFocused: _channelSearchFocus.hasFocus ||
          _primaryFocusWithin((w) => w is EditableText || w is TextField),
      digitEntryPending: _digitEntry.isNotEmpty,
      controlFocused: _primaryFocusWithin((w) =>
          w is Slider ||
          w is EditableText ||
          w is TextField ||
          w is IconButton ||
          w is ButtonStyleButton ||
          w is InkWell ||
          w is PopupMenuButton ||
          w is DropdownButton ||
          w is ChoiceChip ||
          w is ActionChip ||
          w is FilterChip ||
          w is InputChip ||
          w is Switch ||
          w is Checkbox ||
          w is Radio),
    );
    if (fallsThrough) return KeyEventResult.ignored;
    var handled = false;
    for (final binding in _keys.entries) {
      if (binding.key.accepts(event, HardwareKeyboard.instance)) {
        binding.value();
        handled = true;
      }
    }
    if (!handled && key == LogicalKeyboardKey.numpadEnter && _digitEntry.isNotEmpty) {
      _digitTimer?.cancel();
      _commitDigitEntry();
      handled = true;
    }
    return handled ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  // ------------------------------------------------------ stats overlay

  void _toggleStats() {
    _showStats = !_showStats;
    _statsTimer?.cancel();
    _statsTimer = null;
    if (_showStats) {
      unawaited(_pollStats());
      _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(_pollStats()));
    }
    if (mounted) setState(() {});
    _poke();
  }

  bool _statsBusy = false;

  /// One read at a time (a slow player can take over a second), and a
  /// read that finishes after the title changed is dropped.
  Future<void> _pollStats() async {
    if (!_showStats || _closing || _statsBusy) return;
    _statsBusy = true;
    final session = _session;
    try {
      await _readStats(session);
    } finally {
      _statsBusy = false;
    }
  }

  Future<void> _readStats(int session) async {
    final ar = S.of(context).ar;
    String fmtBitrate(String? raw) {
      final v = double.tryParse(raw ?? '');
      if (v == null || v <= 0) return '—';
      return v >= 1000000 ? '${(v / 1000000).toStringAsFixed(1)} Mbps' : '${(v / 1000).round()} kbps';
    }
    try {
      final dynamic native = player.platform;
      Future<String?> prop(String name) async {
        try {
          final v = '${await native.getProperty(name)}'.trim();
          return v.isEmpty || v == 'null' ? null : v;
        } catch (_) {
          return null;
        }
      }
      final w = player.state.width, h = player.state.height;
      final cacheSecs = double.tryParse(await prop('demuxer-cache-duration') ?? '');
      final rows = <(String, String)>[
        (ar ? 'الدقة' : 'Resolution', (w != null && h != null && w > 0) ? '$w×$h' : '—'),
        (ar ? 'الكودك' : 'Codec', await prop('video-codec') ?? '—'),
        ('FPS', await prop('estimated-vf-fps') ?? await prop('container-fps') ?? '—'),
        (ar ? 'معدل البيانات' : 'Bitrate', fmtBitrate(await prop('video-bitrate'))),
        (ar ? 'فك التشفير' : 'Decoder', await prop('hwdec-current') ?? '—'),
        (ar ? 'فريمات ساقطة' : 'Dropped frames',
            await prop('frame-drop-count') ?? await prop('decoder-frame-drop-count') ?? '—'),
        (ar ? 'البفر' : 'Buffer', cacheSecs == null ? '—' : '${cacheSecs.toStringAsFixed(1)}s'),
      ];
      if (_showStats && mounted && session == _session) _stats.value = rows;
    } catch (_) {
      if (_showStats && mounted && session == _session) _stats.value = [(ar ? 'الإحصائيات' : 'Stats', '—')];
    }
  }

  Widget _statsOverlay(S s) {
    return PositionedDirectional(
      top: 76,
      start: 20,
      child: IgnorePointer(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0xCC101216),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
          ),
          child: ValueListenableBuilder<List<(String, String)>>(
            valueListenable: _stats,
            builder: (_, rows, __) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.ar ? 'إحصائيات التشغيل' : 'Playback stats',
                    style: const TextStyle(color: kOnMedia, fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 6),
                for (final (label, value) in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 1.5),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      SizedBox(width: 118, child: Text(label,
                          style: const TextStyle(color: kOnMediaMuted, fontSize: 12.5))),
                      Text(value, style: const TextStyle(
                          color: kOnMedia, fontSize: 12.5, fontWeight: FontWeight.w600)),
                    ]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------ picture & sound

  /// Icon + level-bar feedback for volume/brightness (no emoji toasts).
  void _flashLevel(IconData icon, String label, double fraction) {
    _showFeedback(_Feedback(icon: icon, label: label, level: fraction.clamp(0.0, 1.0), align: Alignment.center),
        hold: const Duration(milliseconds: 900));
  }

  void _flash(String text, {Duration duration = const Duration(milliseconds: 1300)}) {
    _toastTimer?.cancel();
    setState(() => _toast = text);
    _toastTimer = Timer(duration, () {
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
      _flashLevel(Icons.brightness_6_rounded, '${_brightness >= 0 ? '+' : ''}${_brightness.round()}', (_brightness + 60) / 120);
    } else {
      setState(() {});
    }
  }

  /// Mute, and unmute back to the level that was playing before.
  void _toggleMute() {
    if (_volume > 0) {
      _unmuteVolume = _volume;
      unawaited(_setVolume(0));
    } else {
      unawaited(_setVolume(_unmuteVolume > 0 ? _unmuteVolume : 100));
    }
  }

  void _onSwipeStart(PointerPanZoomStartEvent e) {
    _swipe = Offset.zero;
    _swipeSteps = 0;
    _swipeBase = current.isLive || _ended ? null : player.state.position;
  }

  void _onSwipeUpdate(PointerPanZoomUpdateEvent e) {
    if (_anyPanel || (e.scale - 1).abs() > 0.02) return; // pinch, or a panel is open
    _swipe = e.pan;
    final base = _swipeBase;
    if (base == null || _swipe.dy.abs() > _swipe.dx.abs()) return;
    final steps = (_swipe.dx / _swipeSeekStep).truncate();
    if (steps == _swipeSteps) return;
    _swipeSteps = steps;
    final d = player.state.duration;
    var target = base + Duration(seconds: steps * 10);
    if (target < Duration.zero) target = Duration.zero;
    if (d > Duration.zero && target > d) target = d;
    _poke();
    _flash('${steps > 0 ? '+' : ''}${steps * 10}s');
    unawaited(_seekTo(target));
  }

  void _onSwipeEnd(PointerPanZoomEndEvent e) {
    final swipe = _swipe;
    _swipe = Offset.zero;
    _swipeBase = null;
    if (!current.isLive || _anyPanel) return;
    if (swipe.dx.abs() >= _swipeZap && swipe.dx.abs() > swipe.dy.abs()) _zap(swipe.dx > 0 ? 1 : -1);
  }

  Future<void> _setVolume(double v, {bool flash = true}) async {
    _volume = v.clamp(0, 200).toDouble();
    if (_volumeListenable.value != _volume) _volumeListenable.value = _volume;
    app.db.setKv('player_volume', '${_volume.round()}');
    if (_volume <= 100) {
      await player.setVolume(_volume);
    } else {
      try {
        final dynamic native = player.platform;
        await native.setProperty('volume', '${_volume.round()}');
      } catch (_) {}
    }
    if (!mounted) return;
    if (flash) {
      _flashLevel(_volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded, '${_volume.round()}%', _volume / 100);
    }
    // No setState: chrome volume + panel listen to _volumeListenable.
  }

  // --------------------------------------------------- picture / subtitles

  void _cycleFit() {
    final s = S.of(context);
    setState(() {
      _fit = switch (_fit) { BoxFit.contain => BoxFit.cover, BoxFit.cover => BoxFit.fill, _ => BoxFit.contain };
    });
    app.db.setKv('video_fit', switch (_fit) { BoxFit.cover => 'cover', BoxFit.fill => 'fill', _ => 'contain' });
    _flash(switch (_fit) {
      BoxFit.cover => s.ar ? 'ملء الشاشة' : 'Fill screen',
      BoxFit.fill => s.ar ? 'مط الصورة' : 'Stretch',
      _ => s.ar ? 'الحجم الأصلي' : 'Fit',
    });
  }

  Future<void> _setSubScale(double v) async {
    _subScale = v.clamp(0.5, 2.5).toDouble();
    app.db.setKv('sub_scale', _subScale.toStringAsFixed(2));
    try {
      final dynamic native = player.platform;
      await native.setProperty('sub-scale', _subScale.toStringAsFixed(2));
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _setSubProperty(String key, String value) async {
    try {
      final dynamic native = player.platform;
      await native.setProperty(key, value);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  Future<void> _setSubBox(bool on) async {
    _subBox = on;
    app.db.setKv('sub_back', on ? '1' : null);
    await _setSubProperty('sub-border-style', on ? 'opaque-box' : 'outline-and-shadow');
    if (on) await _setSubProperty('sub-back-color', '0.0/0.0/0.0/0.62');
    await _setSubProperty('sub-shadow-offset', on ? '0' : '1');
  }

  Future<void> _setSubColor(String color) async {
    _subColor = color;
    app.db.setKv('sub_color', color == 'yellow' ? 'yellow' : null);
    await _setSubProperty('sub-color', color == 'yellow' ? '#FFFF00' : '#FFFFFF');
  }

  Future<void> _setSubPos(int pos) async {
    _subPos = pos.clamp(60, 100);
    app.db.setKv('sub_pos', _subPos == 100 ? null : '$_subPos');
    await _setSubProperty('sub-pos', '$_subPos');
  }

  Future<void> _setSubDelay(double v) async {
    _subDelay = double.parse(v.clamp(-3.0, 3.0).toStringAsFixed(1));
    await _setSubProperty('sub-delay', _subDelay.toStringAsFixed(1));
  }

  Future<void> _setNightAudio(bool on) async {
    _nightAudio = on;
    app.db.setKv('audio_night', on ? '1' : null);
    await _setSubProperty('af', on ? nightAudioFilter : '');
    _flash(on
        ? (S.of(context).ar ? 'الوضع الليلي شغال' : 'Night mode on')
        : (S.of(context).ar ? 'الوضع الليلي مقفول' : 'Night mode off'));
  }

  Future<void> _setDeinterlace(bool on) async {
    _deinterlace = on;
    app.db.setKv('deinterlace', on ? '1' : null);
    await _setSubProperty('deinterlace', on ? 'yes' : 'no');
  }

  Future<void> _setAudioDelay(double v) async {
    _audioDelay = double.parse(v.clamp(-3.0, 3.0).toStringAsFixed(1));
    try {
      final dynamic native = player.platform;
      await native.setProperty('audio-delay', _audioDelay.toStringAsFixed(1));
    } catch (_) {}
    if (mounted) setState(() {});
  }

  void _zapTo(int index) {
    final r = current;
    if (!r.isLive || r.channels.isEmpty) return;
    _previousChannel = r;
    final next = liveRequest(r.channels[index], list: r.channels);
    setState(() {
      current = next;
      _channelsOpen = false;
    });
    _nowPlaying.notifyItemChanged();
    _showZapBanner();
    _open(next);
  }

  /// Jump back to the previously watched channel (TiviMate "recall").
  void _recallChannel() {
    final prev = _previousChannel;
    if (prev == null || !current.isLive) return;
    _previousChannel = current;
    setState(() => current = prev);
    _nowPlaying.notifyItemChanged();
    _showZapBanner();
    _open(prev);
  }

  // --------------------------------------------------------------------- UI

  // Chrome (controls) visibility: auto-hide with the mouse cursor.
  bool _chrome = true;
  // Chrome subtree stays mounted only while visible or fading out
  // (220 ms); once the fade completes it unmounts so idle playback
  // carries no chrome widgets, listeners or semantics. Reappearing
  // is instant (no fade-in) on mouse move / key / pause / panel.
  bool _chromeMounted = true;
  Timer? _chromeUnmountTimer;
  Timer? _hideTimer;
  bool _episodesOpen = false;
  final _episodeScroll = ScrollController(keepScrollOffset: false);
  double _speed = 1.0;
  List<EpisodeInfo>? _allEpisodes;
  MediaItem? _show;
  Map<String, dynamic>? _showDetails;
  int? _episodesSeason;
  int? _episodesSeriesId;
  bool _episodesLoading = false;
  bool _episodesFailed = false;
  final Map<int, Map<int, ({String? still, String? name, String? overview})>> _episodeStills = {};

  Future<void> _loadEpisodeStills(int sid, int season) async {
    if (!app.tmdb.enabled || _episodeStills.containsKey(season)) return;
    final show = _show;
    if (show == null) return;
    _episodeStills[season] = const {};
    var id = int.tryParse(showTmdbFrom(_showDetails, show) ?? current.tmdb ?? '');
    if (id == null || id <= 0) {
      final found = await app.tmdb.fetch(
        type: 'tv', cacheKey: 'series:$sid', title: show.name,
        year: show.year, language: app.locale.languageCode,
      );
      if (!mounted || _episodesSeriesId != sid) return;
      id = found?.id;
    }
    if (id == null || id <= 0) return;
    final stills = await app.tmdb.season(id, season, app.locale.languageCode);
    if (!mounted || _episodesSeriesId != sid) return;
    setState(() => _episodeStills[season] = stills);
  }

  Future<void> _loadEpisodes(int sid) async {
    if (_episodesLoading) return;
    setState(() { _episodesLoading = true; _episodesFailed = false; });
    try {
      final details = await app.catalog.details(
        'series:$sid', () => app.api.seriesInfo(sid),
        maxAge: const Duration(hours: 6),
        cacheUsable: (data) => parseEpisodes(data).isNotEmpty,
      );
      if (!mounted || _episodesSeriesId != sid) return;
      final eps = parseEpisodes(details);
      final season = eps.any((e) => e.season == current.season)
          ? current.season : (eps.isEmpty ? null : eps.first.season);
      setState(() {
        _showDetails = details;
        _allEpisodes = eps;
        _episodesSeason = season;
      });
      final show = _show;
      if (show != null && app.importTraktEpisodes(show, showTmdbFrom(details, show), eps) > 0) {
        app.bumpProgress();
      }
      if (season != null) unawaited(_loadEpisodeStills(sid, season));
    } catch (_) {
      if (mounted && _episodesSeriesId == sid) setState(() => _episodesFailed = true);
    } finally {
      if (mounted && _episodesSeriesId == sid) {
        setState(() => _episodesLoading = false);
        _positionEpisodeList();
      }
    }
  }

  bool get _anyPanel => _panel || _tracksOpen || _episodesOpen || _channelsOpen;

  void _scheduleChromeUnmount() {
    _chromeUnmountTimer?.cancel();
    _chromeUnmountTimer = Timer(const Duration(milliseconds: 240), () {
      if (!mounted) return;
      final showUi = _chrome || _anyPanel || !player.state.playing;
      final showEnding = _ended && current.isEpisode;
      if ((!showUi || showEnding) && _chromeMounted) {
        setState(() => _chromeMounted = false);
      }
    });
  }

  void _poke() {
    _hideTimer?.cancel();
    _chromeUnmountTimer?.cancel();
    if (!_chrome || !_chromeMounted) {
      setState(() {
        _chrome = true;
        _chromeMounted = true;
      });
    }
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (!mounted || _anyPanel || _hoverChrome || _scrubDrag.value != null) return;
      if (player.state.playing) {
        setState(() => _chrome = false);
        _scheduleChromeUnmount();
      }
    });
  }

  final _clicks = ClickTracker();
  final _clickClock = Stopwatch()..start();
  bool _lastClickToggled = false;

  /// Desktop click on the video: closes an open panel, otherwise plays /
  /// pauses straight away. A second quick click undoes that and toggles
  /// full screen instead, so a double click never leaves it paused.
  void _onDesktopClick(TapUpDetails d) {
    final isDouble = _clicks.isDoubleClick(
        _clickClock.elapsed, d.localPosition.dx, d.localPosition.dy);
    if (isDouble) {
      if (_lastClickToggled) _togglePlayback();
      _lastClickToggled = false;
      unawaited(_toggleFullscreen());
      _poke();
      return;
    }
    if (_anyPanel) {
      _lastClickToggled = false;
      _onSurfaceTap();
      return;
    }
    _lastClickToggled = !_ended;
    _togglePlayback();
    _poke();
  }

  /// The pointer is over the top or bottom controls: they stay up.
  bool _hoverChrome = false;

  Widget _chromeHover(Widget child) => MouseRegion(
        onEnter: (_) => _hoverChrome = true,
        onExit: (_) {
          _hoverChrome = false;
          _poke();
        },
        child: child,
      );

  void _onSurfaceTap() {
    if (_anyPanel) {
      setState(() {
        _panel = false;
        _tracksOpen = false;
        _episodesOpen = false;
        _channelsOpen = false;
      });
      return;
    }
    _hideTimer?.cancel();
    setState(() {
      _chrome = !_chrome;
      if (_chrome) _chromeMounted = true;
    });
    if (_chrome) {
      _poke();
    } else {
      _scheduleChromeUnmount();
    }
  }

  String _speedKey(PlayRequest r) =>
      r.seriesId != null ? 'speed:series:${r.seriesId}' : 'speed:movie:${r.id}';

  Future<void> _setSpeed(double v) async {
    _speed = v;
    if (!current.isLive) app.db.setKv(_speedKey(current), v == 1.0 ? null : '$v');
    await player.setRate(v);
    if (mounted) setState(() {});
  }

  void _openEpisodes() {
    final sid = current.seriesId;
    if (sid == null) return;
    if (_episodesSeriesId != sid) {
      _episodesSeriesId = sid;
      _showDetails = app.catalog.cachedDetails('series:$sid');
      _allEpisodes = _showDetails == null ? null : parseEpisodes(_showDetails!);
      _show = app.catalog.item(MediaKind.series, sid);
      _episodeStills.clear();
    }
    final eps = _allEpisodes ?? const <EpisodeInfo>[];
    _episodesSeason = eps.any((e) => e.season == current.season)
        ? current.season : (eps.isEmpty ? null : eps.first.season);
    setState(() { _episodesOpen = !_episodesOpen; _panel = false; _tracksOpen = false; });
    if (!_episodesOpen) return;
    _positionEpisodeList();
    final show = _show;
    if (show != null && app.importTraktEpisodes(show, showTmdbFrom(_showDetails, show), eps) > 0) {
      app.bumpProgress();
    }
    if (eps.isEmpty) {
      unawaited(_loadEpisodes(sid));
    } else if (_episodesSeason case final season?) {
      unawaited(_loadEpisodeStills(sid, season));
    }
  }

  double get _episodeExtent {
    final narrow = MediaQuery.sizeOf(context).width < 480;
    final textHeight = MediaQuery.textScalerOf(context).scale(14) * 5 + 24;
    return textHeight.clamp(narrow ? 96.0 : 110.0, double.infinity);
  }

  void _positionEpisodeList() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_episodesOpen || !_episodeScroll.hasClients) return;
      final episodes = _allEpisodes ?? const <EpisodeInfo>[];
      final index = episodes.where((episode) => episode.season == _episodesSeason)
          .toList().indexWhere((episode) => episode.id == current.id);
      final position = _episodeScroll.position;
      _episodeScroll.jumpTo(
        ((index - 1) * _episodeExtent).clamp(0.0, position.maxScrollExtent),
      );
    });
  }

  /// Jumps to another episode from the in-player episodes panel.
  Future<void> _switchEpisode(int index) async {
    final show = _show;
    final eps = _allEpisodes;
    if (show == null || eps == null || index < 0 || index >= eps.length) return;
    final session = _session;
    final episode = eps[index];
    final saved = app.progress.get(episodeKey(episode.id));
    final start = await askResume(context, saved,
        '${show.title} · S${episode.season}:E${episode.number}');
    if (!mounted || _closing || session != _session || start == null) return;
    _save();
    _scrobble('stop');
    final r = episodeRequestAt(show, _showDetails, eps, index, startMs: start);
    setState(() {
      current = r;
      _episodesOpen = false;
    });
    _nowPlaying.notifyItemChanged();
    _open(r);
  }

  String _clock(Duration d) => fmtClock(d.inMilliseconds);

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final width = MediaQuery.sizeOf(context).width;
    if (width != _lastWidth) {
      _lastWidth = width;
      // Crossing the small-window threshold flips the VOD scaler; do it
      // after the frame, never as a build side effect on mpv directly.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_closing) unawaited(_syncScaler());
      });
    }
    final showUi = _chrome || _anyPanel || !player.state.playing;
    final showEnding = _ended && current.isEpisode;
    final nextEpisode = current.queue.isEmpty ? null : current.queue.first;

    return Focus(
      autofocus: true,
      onKeyEvent: _onPlayerKeyEvent,
      child: Scaffold(
          backgroundColor: Colors.black,
          body: MouseRegion(
            cursor: showUi ? SystemMouseCursors.basic : SystemMouseCursors.none,
            onHover: (e) {
              // Ignore synthetic moves Windows sends when the cursor is hidden.
              if ((e.position - _lastMouse).distance < 3) return;
              _lastMouse = e.position;
              _poke();
            },
            // Player controls always read left → right (timeline, ±10s), like every
            // major player; Arabic text inside still renders right-to-left.
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Stack(
              fit: StackFit.expand,
              children: [
                Video(key: ValueKey(_videoKey), controller: controller, controls: NoVideoControls, fill: Colors.black, fit: _fit),
                if (_pip)
                  _pipOverlay()
                else ...[
                  // Desktop: a click plays / pauses at once and a double
                  // click toggles full screen (like Netflix in a browser or
                  // the Apple TV app). Touch: a tap shows the controls, and a
                  // double tap seeks ±10s at the sides or pauses in the middle.
                  Listener(
                    onPointerPanZoomStart: _onSwipeStart,
                    onPointerPanZoomUpdate: _onSwipeUpdate,
                    onPointerPanZoomEnd: _onSwipeEnd,
                    child: _desktop
                        ? GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: _onDesktopClick,
                            child: const SizedBox.expand(),
                          )
                        : GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _onSurfaceTap,
                            onDoubleTapDown: (d) => _doubleTapPos = d.localPosition,
                            onDoubleTap: () {
                              if (_anyPanel) return;
                              final w = MediaQuery.sizeOf(context).width;
                              switch (surfaceDoubleTap(
                                  desktop: false,
                                  live: current.isLive,
                                  x: _doubleTapPos?.dx ?? w / 2,
                                  width: w)) {
                                case SurfaceDoubleTap.seekBack:
                                  _doubleTapSeek(-1);
                                case SurfaceDoubleTap.seekForward:
                                  _doubleTapSeek(1);
                                case SurfaceDoubleTap.fullscreen:
                                  _toggleFullscreen();
                                case SurfaceDoubleTap.togglePlay:
                                  _togglePlayback();
                                  _poke();
                              }
                            },
                            child: const SizedBox.expand(),
                          ),
                  ),
                  // Cinematic loading: blurred artwork + title while the
                  // stream starts; a plain spinner for mid-playback rebuffer.
                  StreamBuilder<bool>(
                    stream: player.stream.buffering,
                    initialData: player.state.buffering,
                    builder: (_, snap) {
                      if (!(snap.data ?? false) || _vodError != null) return const SizedBox.shrink();
                      final starting = !_ready || player.state.position < const Duration(seconds: 1);
                      if (!starting) {
                        return Center(
                          child: SizedBox(
                            width: 54, height: 54,
                            child: CircularProgressIndicator(strokeWidth: 3.2, color: kAccent),
                          ),
                        );
                      }
                      return IgnorePointer(child: _loadingOverlay(s));
                    },
                  ),
                  // Transient feedback: play/pause pulse, seek ripple, level bars.
                  IgnorePointer(child: _FeedbackLayer(_feedback)),
                  if (_chromeMounted || showUi)
                    IgnorePointer(
                      ignoring: !showUi || showEnding,
                      child: ExcludeSemantics(
                        excluding: !showUi || showEnding,
                        child: AnimatedOpacity(
                          opacity: showUi && !showEnding ? 1 : 0,
                          // Instant reappear; only the fade-out animates.
                          duration: showUi && !showEnding
                              ? Duration.zero
                              : const Duration(milliseconds: 220),
                          onEnd: () {
                            if (mounted &&
                                (!showUi || showEnding) &&
                                _chromeMounted) {
                              setState(() => _chromeMounted = false);
                            }
                          },
                          child: _chromeLayer(context, s),
                        ),
                      ),
                    ),
                  if (_toast != null)
                    Align(
                      alignment: const Alignment(0, -0.55),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        decoration: BoxDecoration(
                          color: mediaPalette.surface.withValues(alpha: 0.85),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(_toast!,
                            style: const TextStyle(color: kOnMedia, fontSize: 20, fontWeight: FontWeight.w700)),
                      ),
                    ),
                  // Skip intro / up next stay visible even when the chrome hides.
                  PositionedDirectional(
                    end: 16,
                    bottom: showUi ? 174 : 40,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      child: _showNext && !_autoplayCancelled && !_anyPanel && !showEnding && nextEpisode != null
                          ? ValueListenableBuilder<int>(
                              key: ValueKey(('next', nextEpisode.id)),
                              valueListenable: _nextCount,
                              builder: (context, left, _) => _UpNextCard(
                                next: nextEpisode,
                                secondsLeft: left,
                                windowSeconds: upNextSeconds,
                                onPlay: _playNext,
                                onCancel: () {
                                  _stopNextCountdown();
                                  setState(() => _autoplayCancelled = true);
                                },
                              ),
                            )
                          : _showCredits && !_anyPanel && !showEnding
                              ? _OverlayButton(
                                  key: const ValueKey('credits'),
                                  icon: Icons.fast_forward_rounded,
                                  label: s.ar ? 'تخطي التتر' : 'Skip credits',
                                  onTap: _skipCredits,
                                )
                              : _showSkip && !_anyPanel
                                  ? _OverlayButton(
                                      key: const ValueKey('skip'),
                                      icon: Icons.fast_forward_rounded,
                                      label: s.ar ? 'تخطي المقدمة' : 'Skip intro',
                                      onTap: _skipIntro,
                                    )
                                  : const SizedBox.shrink(),
                    ),
                  ),
                  // Zap banner: independent of chrome, auto-fades.
                  if (current.isLive && _zapBanner && !_channelsOpen)
                    PositionedDirectional(
                      start: 24,
                      bottom: showUi ? 148 : 28,
                      child: IgnorePointer(child: _zapBannerCard(s)),
                    ),
                  if (_digitEntry.isNotEmpty)
                    Align(
                      alignment: const Alignment(0, -0.62),
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 14),
                          decoration: BoxDecoration(
                            color: const Color(0xE615171D),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                          ),
                          child: Text(_digitEntry,
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(
                                  color: kOnMedia, fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: 4)),
                        ),
                      ),
                    ),
                  if (_tracksOpen)
                    PositionedDirectional(
                      top: 76,
                      end: 24,
                      bottom: 16,
                      child: _TracksPanel(
                        player: player,
                        tracksTick: _tracksTick,
                        onAudioTrack: _switchAudioTrack,
                        onSubtitleTrack: _switchSubtitleTrack,
                        isLive: current.isLive,
                        speed: current.isLive ? null : _speed,
                        onSpeed: _setSpeed,
                        subScale: _subScale,
                        onSubScale: _setSubScale,
                        subBox: _subBox,
                        onSubBox: _setSubBox,
                        subColor: _subColor,
                        onSubColor: _setSubColor,
                        subPos: _subPos,
                        onSubPos: _setSubPos,
                        subDelay: _subDelay,
                        onSubDelay: _setSubDelay,
                        onSearchSubtitles:
                            !current.isLive && app.openSubtitlesKey != null ? _searchSubtitles : null,
                        onClose: () => setState(() => _tracksOpen = false),
                      ),
                    ),
                  if (_panel)
                    PositionedDirectional(
                      top: 76,
                      end: 24,
                      bottom: 16,
                      child: _ControlsPanel(
                        volumeListenable: _volumeListenable,
                        brightness: _brightness,
                        onPictureSize: _cycleFit,
                        onPictureInPicture: _desktop ? () {
                          setState(() => _panel = false);
                          _togglePip();
                        } : null,
                        audioDelay: _audioDelay,
                        onAudioDelay: _setAudioDelay,
                        player: player,
                        nightAudio: _nightAudio,
                        onNightAudio: _setNightAudio,
                        deinterlace: _deinterlace,
                        onDeinterlace: _setDeinterlace,
                        onMarkIntroStart: current.isEpisode && current.seriesId != null
                            ? () => _markIntro(start: true) : null,
                        onMarkIntroEnd: current.isEpisode && current.seriesId != null
                            ? () => _markIntro(start: false) : null,
                        onMarkCredits: current.isEpisode && current.seriesId != null ? _markCredits : null,
                        onClearMarks: current.isEpisode && current.seriesId != null &&
                                (_introEndMs != null || _creditsLeftMs != null)
                            ? _clearMarks : null,
                        sleepMinutes: _sleepMinutes,
                        onSleepTimer: _setSleepTimer,
                        onCopyStreamUrl: _copyStreamUrl,
                        onVolume: (v) => _setVolume(v, flash: false),
                        onBrightness: (v) => _setBrightness(v, flash: false),
                        onClose: () => setState(() => _panel = false),
                      ),
                    ),
                  if (_episodesOpen) _episodesDrawer(context, s),
                  if (_channelsOpen) _channelsDrawer(context, s),
                  if (showEnding && !_anyPanel) _episodeEnding(s, nextEpisode),
                  if (_showStats) _statsOverlay(s),
                  if (_vodError != null && !current.isLive) _errorCard(s),
                  if (current.isLive && _live.recovering && !_userPaused)
                    Align(
                      alignment: const Alignment(0, -0.8),
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        ReconnectChip(
                          attempt: _live.attempts,
                          ar: s.ar,
                          onRetry: _live.showManualRetry ? _retryLiveNow : null,
                        ),
                        const SizedBox(height: 6),
                        ValueListenableBuilder<int>(
                          valueListenable: _reconnectInSec,
                          builder: (_, sec, __) => sec <= 0
                              ? const SizedBox.shrink()
                              : Text(
                                  s.ar ? 'المحاولة الجاية بعد $sec ث' : 'Next try in ${sec}s',
                                  style: const TextStyle(
                                      color: kOnMediaMuted, fontSize: 12.5, fontWeight: FontWeight.w600),
                                ),
                        ),
                      ]),
                    ),
                ],
              ],
            ),
            ),
          ),
        ),
    );
  }

  Widget _loadingOverlay(S s) {
    final r = current;
    return Stack(fit: StackFit.expand, children: [
      if (r.image != null)
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: NetImage(r.image, fit: BoxFit.cover, decodeWidth: 960),
        ),
      const ColoredBox(color: Color(0x99000000)),
      Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (r.image != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: SizedBox(
                width: r.isLive ? 120 : 92,
                height: r.isLive ? 120 : 138,
                child: NetImage(r.image, fit: r.isLive ? BoxFit.contain : BoxFit.cover, decodeWidth: 240),
              ),
            ),
          const SizedBox(height: 18),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(r.title, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                style: const TextStyle(color: kOnMedia, fontSize: 24, fontWeight: FontWeight.w800)),
          ),
          if (r.subtitle != null) ...[
            const SizedBox(height: 4),
            Text(r.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: kOnMediaMuted, fontSize: 14)),
          ],
          const SizedBox(height: 20),
          SizedBox(width: 44, height: 44,
              child: CircularProgressIndicator(strokeWidth: 3.2, color: kAccent)),
          const SizedBox(height: 12),
          StreamBuilder<int>(
            stream: player.stream.position.map((d) => d.inSeconds).distinct(),
            initialData: 0,
            builder: (_, __) {
              final dur = player.state.duration.inMilliseconds;
              final buf = player.state.buffer.inMilliseconds;
              final pct = dur > 0 && buf > 0 ? (buf / dur * 100).clamp(0, 100).round() : null;
              return Text(
                pct == null
                    ? (s.ar ? 'بنجهّز التشغيل…' : 'Preparing playback…')
                    : (s.ar ? 'اتحمّل $pct%' : 'Buffered $pct%'),
                style: const TextStyle(color: kOnMediaMuted, fontSize: 13.5, fontWeight: FontWeight.w600),
              );
            },
          ),
        ]),
      ),
    ]);
  }

  Widget _episodeEnding(S s, PlayRequest? next) {
    return ColoredBox(
      color: const Color(0xCE000000),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Directionality(
              textDirection: s.ar ? TextDirection.rtl : TextDirection.ltr,
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  next == null
                      ? (s.ar ? 'خلصت آخر حلقة متاحة' : 'Last available episode finished')
                      : (s.ar ? 'الحلقة خلصت' : 'Episode finished'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kOnMedia, fontSize: 24, fontWeight: FontWeight.w700),
                ),
                if (next?.subtitle case final subtitle?)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(subtitle, textAlign: TextAlign.center),
                  ),
                const SizedBox(height: 20),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: next == null ? _replayEpisode : _playNext,
                      icon: Icon(next == null ? Icons.replay_rounded : Icons.skip_next_rounded),
                      label: Text(next == null
                          ? (s.ar ? 'إعادة الحلقة' : 'Replay episode')
                          : s.nextEpisode),
                    ),
                    OutlinedButton(
                      onPressed: () => Navigator.of(context).maybePop(),
                      child: Text(s.ar ? 'رجوع' : 'Back'),
                    ),
                  ],
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _btn(IconData icon, VoidCallback? onTap, {String? tip, double size = 28, Color? color}) => IconButton(
        tooltip: tip,
        // Plain icons over the video, with a soft circle only on hover or
        // keyboard focus, like the Apple TV app and Netflix: a row of grey
        // discs read as a toolbar and covered the picture.
        style: IconButton.styleFrom(
          backgroundColor: Colors.transparent,
          foregroundColor: kOnMedia,
          hoverColor: Colors.white.withValues(alpha: 0.14),
          focusColor: Colors.white.withValues(alpha: 0.18),
          highlightColor: Colors.white.withValues(alpha: 0.22),
          disabledBackgroundColor: Colors.transparent,
          minimumSize: const Size(TouchTarget.min, TouchTarget.min),
        ).copyWith(
          // Visible accent ring when keyboard-focused (spec Wave 1).
          side: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused)
                ? BorderSide(color: kAccent, width: 2)
                : BorderSide.none,
          ),
        ),
        onPressed: onTap == null
            ? null
            : () {
                onTap();
                _poke();
              },
        iconSize: size,
        icon: Icon(macIcon(icon), color: color ?? kOnMedia),
      );

  Widget _chromeLayer(BuildContext context, S s) {
    final r = current;
    return Stack(children: [
      // ---------------- top gradient + bar
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        child: _chromeHover(Container(
          // macOS windowed: clear the traffic lights of the see-through title bar.
          padding: EdgeInsets.fromLTRB(16, 14 + MediaQuery.paddingOf(context).top, 16, 40),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xCC000000), Color(0x00000000)],
            ),
          ),
          child: Row(children: [
            _btn(Icons.arrow_back_rounded,
                () => _fullscreen ? _toggleFullscreen(false) : Navigator.of(context).maybePop(),
                tip: MaterialLocalizations.of(context).backButtonTooltip),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Row(children: [
                  if (r.isLive) ...[LiveBadge(label: s.ar ? 'مباشر' : 'LIVE'), const SizedBox(width: 10)],
                  Flexible(
                    child: Text(r.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kOnMedia, fontSize: 19, fontWeight: FontWeight.w700)),
                  ),
                  if (_variants.length > 1) ...[
                    const SizedBox(width: 10),
                    Builder(
                      builder: (chipContext) => _QualityChip(
                        label: qualityLabel((_variants.where((v) => v.id == r.id).firstOrNull ?? _variants.first).quality),
                        onTap: () {
                          final box = chipContext.findRenderObject() as RenderBox?;
                          final at = box == null ? Offset.zero : box.localToGlobal(box.size.bottomLeft(Offset.zero));
                          unawaited(showQualityMenu(chipContext, at, _variants).then((v) {
                            if (v != null) _pickVariant(v);
                          }));
                        },
                      ),
                    ),
                  ],
                ]),
                if ((r.isLive ? _epgLine(s) : r.subtitle) case final sub?)
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Color(0xCCFFFFFF), fontSize: 13.5)),
              ]),
            ),
          ]),
        )),
      ),

      // ---------------- center transport (touch / compact only;
      // desktop gets transient feedback instead, Netflix-style)
      if (!_desktop)
        Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (!r.isLive) _btn(Icons.replay_10_rounded, () => _seekBy(-10), size: 44,
                tip: s.ar ? 'رجوع 10 ثواني' : 'Back 10 seconds'),
            const SizedBox(width: 28),
            StreamBuilder<bool>(
              stream: player.stream.playing,
              initialData: player.state.playing,
              builder: (_, snap) => ClipOval(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Material(
                    color: const Color(0x40FFFFFF),
                    shape: const CircleBorder(side: BorderSide(color: Color(0x33FFFFFF))),
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: () {
                        _togglePlayback();
                        _poke();
                      },
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Icon(macIcon((snap.data ?? false) ? Icons.pause_rounded : Icons.play_arrow_rounded),
                            size: 58, color: kOnMedia),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 28),
            if (!r.isLive) _btn(Icons.forward_10_rounded, () => _seekBy(10), size: 44,
                tip: s.ar ? 'تقديم 10 ثواني' : 'Forward 10 seconds'),
          ]),
        ),

      // ---------------- bottom gradient + scrubber + bar
      Positioned(
        left: 0,
        right: 0,
        bottom: 0,
        child: _chromeHover(Container(
          // Narrow windows get the padding back as row width.
          padding: EdgeInsets.fromLTRB(
              MediaQuery.sizeOf(context).width < 760 ? 12 : 24, 60,
              MediaQuery.sizeOf(context).width < 760 ? 12 : 24, 14),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [Color(0xE6000000), Color(0x00000000)],
            ),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (r.isLive) _liveStrip(s) else _scrubber(),
            const SizedBox(height: 6),
            LayoutBuilder(builder: (context, box) {
              // Compact (<760) drops what already lives in a panel (speed,
              // PiP, volume slider) so the row cannot overflow; very
              // narrow rows also drop ±10s / zap. See playerChromeLayout.
              final chrome = playerChromeLayout(box.maxWidth);
              return Row(children: [
                // ---- bottom-left: transport + volume + time
                StreamBuilder<bool>(
                  stream: player.stream.playing,
                  initialData: player.state.playing,
                  builder: (_, snap) => _btn(
                    (snap.data ?? false) ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    _togglePlayback,
                    size: 34,
                    tip: '${(snap.data ?? false) ? (s.ar ? 'إيقاف مؤقت' : 'Pause') : (s.ar ? 'تشغيل' : 'Play')} (Space)',
                  ),
                ),
                if (!r.isLive && chrome.showSeekOrZap) ...[
                  _btn(Icons.replay_10_rounded, () => _seekBy(-10),
                      tip: '${s.ar ? 'رجوع 10 ثواني' : 'Back 10 seconds'} (J)'),
                  _btn(Icons.forward_10_rounded, () => _seekBy(10),
                      tip: '${s.ar ? 'تقديم 10 ثواني' : 'Forward 10 seconds'} (L)'),
                ],
                if (r.isLive && r.channels.length > 1 && chrome.showSeekOrZap) ...[
                  _btn(Icons.keyboard_arrow_left_rounded, () => _zap(-1),
                      tip: s.ar ? 'القناة السابقة' : 'Previous channel'),
                  _btn(Icons.keyboard_arrow_right_rounded, () => _zap(1),
                      tip: s.ar ? 'القناة التالية' : 'Next channel'),
                ],
                ValueListenableBuilder<double>(
                  valueListenable: _volumeListenable,
                  builder: (_, volume, __) => _VolumeControl(
                    volume: volume,
                    expandAlways: !_desktop,
                    collapseSlider: chrome.collapseVolumeSlider,
                    muteTip: '${volume == 0 ? (s.ar ? 'تشغيل الصوت' : 'Unmute') : (s.ar ? 'كتم الصوت' : 'Mute')} (M)',
                    onMute: () { _toggleMute(); _poke(); },
                    onChanged: (v) { _setVolume(v, flash: false); _poke(); },
                  ),
                ),
                if (!r.isLive && chrome.showTime)
                  StreamBuilder<int>(
                    stream: player.stream.position.map((d) => d.inSeconds).distinct(),
                    initialData: player.state.position.inSeconds,
                    builder: (_, snap) {
                      final pos = Duration(seconds: snap.data ?? 0);
                      final rem = player.state.duration - pos;
                      final remClamped = rem.isNegative ? Duration.zero : rem;
                      final endsAt = DateTime.now().add(Duration(
                          milliseconds: (remClamped.inMilliseconds / (_speed <= 0 ? 1 : _speed)).round()));
                      final endsLabel = MaterialLocalizations.of(context)
                          .formatTimeOfDay(TimeOfDay.fromDateTime(endsAt));
                      return Padding(
                        padding: const EdgeInsetsDirectional.only(start: 10),
                        child: Text(
                          '${_clock(pos)} / -${_clock(remClamped)} · ${s.ar ? 'ينتهي' : 'Ends'} $endsLabel',
                          style: const TextStyle(color: kOnMedia, fontSize: 13.5, fontWeight: FontWeight.w600),
                        ),
                      );
                    },
                  ),
                const Spacer(),
                // ---- bottom-right: episodes, audio/subs, speed, PiP, fullscreen
                if (r.isEpisode && r.queue.isNotEmpty && chrome.showNextEpisode)
                  FilledButton.icon(
                    onPressed: _ready ? () { _playNext(); _poke(); } : null,
                    icon: const Icon(Icons.skip_next_rounded),
                    label: Text(s.nextEpisode),
                  ),
                if (r.isEpisode && r.seriesId != null)
                  _btn(Icons.video_library_rounded, () { _openEpisodes(); _poke(); },
                      tip: s.ar ? 'الحلقات' : 'Episodes',
                      color: _episodesOpen ? kAccent : null),
                if (r.isLive && r.channels.length > 1)
                  _btn(Icons.format_list_bulleted_rounded, _openChannels,
                      tip: '${s.ar ? 'القنوات' : 'Channels'} (C)', color: _channelsOpen ? kAccent : null),
                if (r.isLive && _previousChannel != null && chrome.showRecall)
                  _btn(Icons.history_rounded, _recallChannel,
                      tip: '${s.ar ? 'القناة اللي فاتت' : 'Last channel'} (⌫)'),
                _btn(Icons.subtitles_outlined, () => setState(() {
                      _tracksOpen = !_tracksOpen;
                      _panel = false;
                      _episodesOpen = false;
                      _channelsOpen = false;
                    }),
                    tip: s.ar ? 'الصوت والترجمة' : 'Audio & subtitles',
                    color: _tracksOpen ? kAccent : null),
                _btn(Icons.tune_rounded, () => setState(() {
                      _panel = !_panel;
                      _tracksOpen = false;
                      _episodesOpen = false;
                      _channelsOpen = false;
                    }),
                    tip: s.ar ? 'إعدادات الصورة والصوت' : 'Picture & sound settings',
                    color: _panel ? kAccent : null),
                if (!r.isLive && chrome.showSpeed)
                  _SpeedButton(
                    speed: _speed,
                    ar: s.ar,
                    onSpeed: (v) { _setSpeed(v); _poke(); },
                  ),
                if (_desktop && chrome.showPip)
                  _btn(Icons.picture_in_picture_alt_rounded, () => _togglePip(),
                      tip: '${s.ar ? 'صورة داخل صورة' : 'Picture in picture'} (P)',
                      color: _pip ? kAccent : null),
                if (_desktop || _mobile)
                  _btn(_fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                      () => _toggleFullscreen(),
                      tip: '${_fullscreen ? (s.ar ? 'الخروج من ملء الشاشة' : 'Exit fullscreen') : (s.ar ? 'ملء الشاشة' : 'Fullscreen')} (F)',
                      size: 32),
              ]);
            }),
          ]),
        )),
      ),
    ]);
  }

  /// Custom Netflix-style seek bar: painted track that grows on hover/drag,
  /// buffered range, chapter ticks, shaded intro/credits regions, hover
  /// thumbnail bubble with chapter title. Always LTR. Hover/drag state is
  /// in notifiers; position rebuilds are throttled to whole seconds.
  Widget _scrubber() {
    return StreamBuilder<int>(
      stream: player.stream.position.map((d) => d.inSeconds).distinct(),
      initialData: player.state.position.inSeconds,
      builder: (context, snap) {
        final durMs = player.state.duration.inMilliseconds.toDouble();
        final posMs = (snap.data ?? 0) * 1000.0;
        final buffer = durMs <= 0
            ? 0.0
            : (player.state.buffer.inMilliseconds / durMs).clamp(0.0, 1.0).toDouble();
        return LayoutBuilder(builder: (context, box) {
          final width = box.maxWidth;
          double fractionAt(double dx) => width <= 0 ? 0 : (dx / width).clamp(0.0, 1.0).toDouble();
          return Stack(clipBehavior: Clip.none, children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              onHover: (e) => _onScrubHover(fractionAt(e.localPosition.dx)),
              onExit: (_) => _onScrubHover(null),
              child: Focus(
                focusNode: _seekFocus,
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                    return KeyEventResult.ignored;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                    _seekBy(-10);
                    return KeyEventResult.handled;
                  }
                  if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
                    _seekBy(10);
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Semantics(
                  slider: true,
                  label: S.of(context).ar ? 'شريط التقدم' : 'Seek bar',
                  value: durMs <= 0 ? '0%' : '${(posMs / durMs * 100).round()}%',
                  increasedValue: durMs <= 0
                      ? null
                      : '${(((posMs + 10000) / durMs).clamp(0.0, 1.0) * 100).round()}%',
                  decreasedValue: durMs <= 0
                      ? null
                      : '${(((posMs - 10000) / durMs).clamp(0.0, 1.0) * 100).round()}%',
                  onIncrease: () => _seekBy(10),
                  onDecrease: () => _seekBy(-10),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    // Commit on tap-up / drag-end only, never tap-down: a
                    // press that turns into a drag used to seek twice
                    // (once where it landed, once where it was released).
                    // Tap-down just previews, like drag start.
                    onTapDown: (d) {
                      _seekFocus.requestFocus();
                      _scrubDrag.value = fractionAt(d.localPosition.dx);
                      _onScrubPreview(_scrubDrag.value, durMs);
                      _poke();
                    },
                    onTapUp: (d) {
                      final v = fractionAt(d.localPosition.dx);
                      _scrubDrag.value = null;
                      if (durMs > 0) {
                        unawaited(_seekTo(Duration(milliseconds: (v * durMs).round())));
                      }
                      _poke();
                    },
                    onTapCancel: () {
                      if (!_scrubDragging) _scrubDrag.value = null;
                    },
                    onHorizontalDragStart: (d) {
                      _seekFocus.requestFocus();
                      _scrubDragging = true;
                      _scrubDrag.value = fractionAt(d.localPosition.dx);
                      _onScrubPreview(_scrubDrag.value, durMs);
                    },
                    onHorizontalDragUpdate: (d) {
                      _scrubDrag.value = fractionAt(d.localPosition.dx);
                      _onScrubPreview(_scrubDrag.value, durMs);
                    },
                    onHorizontalDragEnd: (_) {
                      _scrubDragging = false;
                      final v = _scrubDrag.value;
                      _scrubDrag.value = null;
                      if (v != null && durMs > 0) {
                        unawaited(_seekTo(Duration(milliseconds: (v * durMs).round())));
                      }
                      _poke();
                    },
                    onHorizontalDragCancel: () {
                      _scrubDragging = false;
                      _scrubDrag.value = null;
                    },
                    child: SizedBox(
                      // 44pt hit area (HIG floor); painted track stays thin.
                      height: TouchTarget.min,
                      width: width,
                      child: ListenableBuilder(
                        listenable: Listenable.merge([_scrubHover, _scrubDrag]),
                        builder: (_, __) {
                          final active = _scrubHover.value != null || _scrubDrag.value != null;
                          final value = durMs <= 0
                              ? 0.0
                              : (_scrubDrag.value ?? (posMs / durMs)).clamp(0.0, 1.0).toDouble();
                          return TweenAnimationBuilder<double>(
                            tween: Tween(end: active ? 6.5 : 4.0),
                            duration: const Duration(milliseconds: 140),
                            builder: (_, trackHeight, ___) => CustomPaint(
                              painter: _SeekBarPainter(
                                value: value,
                                buffer: buffer < value ? value : buffer,
                                trackHeight: trackHeight,
                                accent: kAccent,
                                chapterFractions: durMs <= 0
                                    ? const []
                                    : [for (final c in _chapters) (c.startMs / durMs).clamp(0.0, 1.0).toDouble()],
                                introRange: durMs > 0 && _introEndMs != null
                                    ? ((_introStartMs ?? 0) / durMs, _introEndMs! / durMs)
                                    : null,
                                creditsRange: durMs > 0 && _creditsStartMs != null
                                    ? (_creditsStartMs! / durMs, 1.0)
                                    : null,
                                showThumb: active,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (durMs > 0)
              ListenableBuilder(
                listenable: Listenable.merge([_scrubHover, _scrubDrag]),
                builder: (_, __) {
                  final f = _scrubDrag.value ?? _scrubHover.value;
                  if (f == null) return const SizedBox.shrink();
                  return _scrubBubble(f, durMs, width);
                },
              ),
          ]);
        });
      },
    );
  }

  void _onScrubHover(double? f) {
    if (f == _scrubHover.value) return;
    _scrubHover.value = f;
    if (f == null) return;
    _onScrubPreview(f, player.state.duration.inMilliseconds.toDouble());
    _poke();
  }

  /// Frame preview while hovering/dragging, only when the account allows a
  /// second stream (otherwise it could end the main one).
  void _onScrubPreview(double? f, double durMs) {
    if (f == null || !_seekPreviewAllowed || current.isLive || durMs <= 0) return;
    unawaited(_seekPreview.open(current.url));
    _seekPreview.seek(Duration(milliseconds: (f * durMs).round()));
  }

  String? _chapterTitleAt(double f, double durMs) {
    String? title;
    for (final c in _chapters) {
      if (c.startMs <= f * durMs) {
        if (c.title.isNotEmpty) title = c.title;
      } else {
        break;
      }
    }
    return title;
  }

  /// The time, chapter name and (where allowed) a frame above the pointer.
  Widget _scrubBubble(double f, double durMs, double width) {
    final thumb = _seekPreviewAllowed && _seekPreview.isOpen;
    final chapter = _chapterTitleAt(f, durMs);
    final w = thumb ? 192.0 : 120.0;
    final x = f * width;
    final maxLeft = width - w;
    final left = (x - w / 2).clamp(maxLeft < 0 ? maxLeft : 0.0, maxLeft < 0 ? 0.0 : maxLeft).toDouble();
    return Positioned(
      left: left,
      bottom: 34,
      child: IgnorePointer(
        child: Container(
          width: w,
          padding: const EdgeInsets.all(4),
          decoration: BoxDecoration(
            color: const Color(0xE615171D),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (thumb)
              ClipRRect(
                borderRadius: BorderRadius.circular(7),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: PreviewVideo(
                    preview: _seekPreview,
                    placeholder: const ColoredBox(
                      color: Colors.black,
                      child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
                    ),
                  ),
                ),
              ),
            if (chapter != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(chapter, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
                    style: const TextStyle(color: kOnMediaMuted, fontSize: 11.5, fontWeight: FontWeight.w600)),
              ),
            Padding(
              padding: EdgeInsets.only(top: thumb || chapter != null ? 2 : 2, bottom: 2),
              child: Text(_clock(Duration(milliseconds: (f * durMs).round())),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kOnMedia, fontSize: 13, fontWeight: FontWeight.w700)),
            ),
          ]),
        ),
      ),
    );
  }

  /// Channel-change banner: logo, number, name, quality, now/next + progress.
  Widget _zapBannerCard(S s) {
    final now = DateTime.now();
    EpgEntry? cur;
    EpgEntry? next;
    for (final e in _epg) {
      if (e.isNow(now)) cur ??= e;
      if (e.start.isAfter(now)) {
        next ??= e;
        break;
      }
    }
    final item = _currentChannelItem;
    final seconds = cur == null ? 0 : cur.end.difference(cur.start).inSeconds;
    final fraction = cur == null || seconds <= 0
        ? null
        : (now.difference(cur.start).inSeconds / seconds).clamp(0.0, 1.0);
    String hm(DateTime t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    return Directionality(
      textDirection: s.ar ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        width: (MediaQuery.sizeOf(context).width - 48).clamp(0.0, 460.0),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xE615171D),
          border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
          borderRadius: BorderRadius.circular(18),
          boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24)],
        ),
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 64,
              height: 64,
              child: current.image == null
                  ? const ColoredBox(
                      color: Color(0xFF252831), child: Icon(Icons.live_tv_rounded, color: Colors.white70))
                  : NetImage(current.image, fit: BoxFit.contain, decodeWidth: 128),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(children: [
                Text('${_currentChannelNumber}',
                    textDirection: TextDirection.ltr,
                    style: TextStyle(color: kAccent, fontSize: 15, fontWeight: FontWeight.w800)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(current.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kOnMedia, fontSize: 17, fontWeight: FontWeight.w800)),
                ),
                if (item != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(qualityLabel(item.quality),
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(color: kOnMedia, fontSize: 11, fontWeight: FontWeight.w700)),
                  ),
              ]),
              if (cur != null) ...[
                const SizedBox(height: 4),
                Text('${s.ar ? 'الآن' : 'Now'}: ${cur.title}  ${hm(cur.start)}–${hm(cur.end)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xE6FFFFFF), fontSize: 13)),
              ],
              if (next != null) ...[
                const SizedBox(height: 2),
                Text('${s.ar ? 'بعده' : 'Next'}: ${next.title}  ${hm(next.start)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Color(0xBFFFFFFF), fontSize: 12.5)),
              ],
              if (fraction != null) ...[
                const SizedBox(height: 8),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                      value: fraction,
                      minHeight: 4,
                      color: kAccent,
                      backgroundColor: const Color(0x40FFFFFF)),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _liveStrip(S s) {
    final now = DateTime.now();
    final currentProgram = _epg.where((e) => e.isNow(now)).cast<EpgEntry?>().firstWhere((_) => true, orElse: () => null);
    final nextProgram = _epg.where((e) => e.start.isAfter(now)).cast<EpgEntry?>().firstWhere((_) => true, orElse: () => null);
    final seconds = currentProgram == null ? 0 : currentProgram.end.difference(currentProgram.start).inSeconds;
    final fraction = currentProgram == null || seconds <= 0
        ? null
        : (now.difference(currentProgram.start).inSeconds / seconds).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xB315171D),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 52, height: 52,
            child: current.image == null
                ? const ColoredBox(color: Color(0xFF252831), child: Icon(Icons.live_tv_rounded, color: Colors.white70))
                : NetImage(current.image, fit: BoxFit.contain, decodeWidth: 104),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: const Color(0xFFE5243B), borderRadius: BorderRadius.circular(6)),
              child: Text(s.ar ? 'مباشر' : 'LIVE', style: const TextStyle(color: kOnMedia, fontSize: 11, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(currentProgram?.title ?? current.title,
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: kOnMedia, fontWeight: FontWeight.w700))),
          ]),
          if (nextProgram != null) ...[
            const SizedBox(height: 3),
            Text('${s.ar ? 'التالي' : 'Next'}: ${nextProgram.title}',
              maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xBFFFFFFF), fontSize: 12)),
          ],
          if (fraction != null) ...[
            const SizedBox(height: 7),
            ClipRRect(borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: fraction, minHeight: 4, color: kAccent, backgroundColor: const Color(0x40FFFFFF))),
          ],
        ])),
      ]),
    );
  }

  Widget _channelsDrawer(BuildContext context, S s) {
    final list = current.channels;
    // Grouping: all / favorites / recents (recents keep watch order).
    final recentRank = <int, int>{
      for (var i = 0; i < app.prefs.recentLive.length; i++) app.prefs.recentLive[i]: i,
    };
    var indices = [for (var i = 0; i < list.length; i++) i];
    if (_channelGroup == 1) {
      indices = indices.where((i) => _favChannelIds.contains(list[i].id)).toList();
    } else if (_channelGroup == 2) {
      indices = indices.where((i) => recentRank.containsKey(list[i].id)).toList()
        ..sort((a, b) => recentRank[list[a].id]!.compareTo(recentRank[list[b].id]!));
    }
    final q = normalizeForSearch(_channelQuery.trim());
    if (q.isNotEmpty) {
      indices = indices.where((i) => list[i].norm.contains(q)).toList();
    }
    final now = DateTime.now();
    String hm(DateTime t) =>
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

    Widget chip(int group, String label, IconData icon) {
      final selected = _channelGroup == group;
      return ChoiceChip(
        avatar: Icon(icon, size: 16, color: selected ? kOnMedia : kOnMediaMuted),
        label: Text(label),
        selected: selected,
        showCheckmark: false,
        selectedColor: kAccent,
        backgroundColor: Colors.white.withValues(alpha: 0.08),
        labelStyle: TextStyle(
            color: selected ? kOnMedia : kOnMediaMuted, fontWeight: FontWeight.w700, fontSize: 13),
        side: BorderSide.none,
        onSelected: (_) => setState(() => _channelGroup = group),
      );
    }

    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: (MediaQuery.sizeOf(context).width * 0.92).clamp(0.0, 400.0),
      child: Material(
        color: mediaPalette.surface.withValues(alpha: 0.97),
        child: Directionality(
          textDirection: s.ar ? TextDirection.rtl : TextDirection.ltr,
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 10, 8),
              child: Row(children: [
                Text(s.ar ? 'القنوات' : 'Channels',
                    style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                const Spacer(),
                IconButton(
                    onPressed: () => setState(() => _channelsOpen = false),
                    icon: const Icon(Icons.close_rounded)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: TextField(
                controller: _channelSearchCtrl,
                focusNode: _channelSearchFocus,
                onChanged: (v) => setState(() => _channelQuery = v),
                decoration: InputDecoration(
                  hintText: s.ar ? 'دوّر على قناة…' : 'Search channels…',
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _channelQuery.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear_rounded, size: 18),
                          onPressed: () {
                            _channelSearchCtrl.clear();
                            setState(() => _channelQuery = '');
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: Colors.white.withValues(alpha: 0.07),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Row(children: [
                chip(0, s.ar ? 'الكل' : 'All', Icons.live_tv_rounded),
                const SizedBox(width: 8),
                chip(1, s.ar ? 'المفضلة' : 'Favorites', Icons.star_rounded),
                const SizedBox(width: 8),
                chip(2, s.ar ? 'الأخيرة' : 'Recents', Icons.history_rounded),
              ]),
            ),
            Expanded(
              child: indices.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _channelGroup == 1
                              ? (s.ar ? 'لسه مفيش قنوات مفضلة هنا' : 'No favorite channels here yet')
                              : _channelGroup == 2
                                  ? (s.ar ? 'لسه ما شاهدتش قنوات من القائمة دي' : 'Nothing watched from this list yet')
                                  : (s.ar ? 'مفيش قناة بالاسم ده' : 'No channel matches that name'),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kOnMediaMuted),
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                      itemCount: indices.length,
                      itemExtent: 72,
                      itemBuilder: (c, row) {
                        final i = indices[row];
                        final m = list[i];
                        final isCur = m.id == current.id;
                        final prog = _drawerNow[m.id];
                        final secs = prog == null ? 0 : prog.end.difference(prog.start).inSeconds;
                        final fraction = prog == null || secs <= 0
                            ? null
                            : (now.difference(prog.start).inSeconds / secs).clamp(0.0, 1.0);
                        return Material(
                          color: isCur ? kAccent.withValues(alpha: 0.18) : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: isCur ? null : () => _zapTo(i),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              child: Row(children: [
                                SizedBox(
                                  width: 34,
                                  child: Text('${m.channelNum ?? i + 1}',
                                      textDirection: TextDirection.ltr,
                                      style: const TextStyle(color: kOnMediaMuted, fontSize: 12)),
                                ),
                                SizedBox(
                                    width: 56,
                                    height: 42,
                                    child: NetImage(m.image, fit: BoxFit.contain, decodeWidth: 112)),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Row(children: [
                                        Expanded(
                                          child: Text(m.title,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                  fontWeight: FontWeight.w700,
                                                  color: isCur ? kAccent : kOnMedia)),
                                        ),
                                        if (_favChannelIds.contains(m.id))
                                          const Icon(Icons.star_rounded, size: 15, color: Color(0xFFFFC24B)),
                                        const SizedBox(width: 6),
                                        Text(qualityLabel(m.quality),
                                            textDirection: TextDirection.ltr,
                                            style: const TextStyle(color: kOnMediaMuted, fontSize: 11)),
                                      ]),
                                      if (prog != null) ...[
                                        const SizedBox(height: 2),
                                        Text('${prog.title}  ${hm(prog.start)}–${hm(prog.end)}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(color: kOnMediaMuted, fontSize: 12)),
                                        if (fraction != null) ...[
                                          const SizedBox(height: 5),
                                          ClipRRect(
                                            borderRadius: BorderRadius.circular(3),
                                            child: LinearProgressIndicator(
                                                value: fraction,
                                                minHeight: 3,
                                                color: kAccent,
                                                backgroundColor: const Color(0x30FFFFFF)),
                                          ),
                                        ],
                                      ],
                                    ],
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _episodesDrawer(BuildContext context, S s) {
    final eps = _allEpisodes ?? const <EpisodeInfo>[];
    final seasons = eps.map((e) => e.season).toSet().toList()..sort();
    final season = _episodesSeason ?? (seasons.isEmpty ? null : seasons.first);
    final list = eps.asMap().entries.where((entry) => entry.value.season == season).toList();
    final narrow = MediaQuery.sizeOf(context).width < 480;
    final progress = current.seriesId == null ? const <int, ProgressEntry>{} : app.progress.forSeries(current.seriesId!);
    return PositionedDirectional(
      top: 0,
      bottom: 0,
      end: 0,
      width: narrow ? MediaQuery.sizeOf(context).width * 0.92 : 430,
      child: Material(
        color: mediaPalette.surface.withValues(alpha: 0.97),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 10, 8),
            child: Row(children: [
              Text(s.ar ? 'الحلقات' : 'Episodes', style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
              const Spacer(),
              if (seasons.length > 1)
                DropdownButton<int>(
                  value: season,
                  underline: const SizedBox.shrink(),
                  dropdownColor: mediaPalette.surface2,
                  items: [for (final n in seasons) DropdownMenuItem(value: n, child: Text('${s.season} $n'))],
                  onChanged: (v) {
                    setState(() => _episodesSeason = v);
                    _positionEpisodeList();
                    if (v != null && current.seriesId != null) unawaited(_loadEpisodeStills(current.seriesId!, v));
                  },
                ),
              IconButton(onPressed: () => setState(() => _episodesOpen = false), icon: const Icon(Icons.close_rounded)),
            ]),
          ),
          if (_episodesLoading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (eps.isEmpty)
            Expanded(child: Center(child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(_episodesFailed ? (s.ar ? 'تعذّر تحميل الحلقات.' : 'Could not load episodes.')
                    : (s.ar ? 'لم يرسل المزود حلقات لهذا المسلسل.' : 'The provider returned no episodes.'),
                  textAlign: TextAlign.center, style: const TextStyle(color: kOnMediaMuted)),
                const SizedBox(height: 12),
                OutlinedButton.icon(onPressed: () => _loadEpisodes(current.seriesId!),
                    icon: const Icon(Icons.refresh_rounded), label: Text(s.ar ? 'إعادة المحاولة' : 'Try again')),
              ]),
            )))
          else
            Expanded(
              child: ListView.builder(
                controller: _episodeScroll,
                itemExtent: _episodeExtent,
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 20),
                itemCount: list.length,
                itemBuilder: (c, i) {
                  final entry = list[i];
                  final e = entry.value;
                  final idx = entry.key;
                  final p = progress[e.id];
                  final isCur = e.id == current.id;
                  final frac = (p?.watched ?? false) ? 1.0 : (p == null || p.queued ? 0.0 : p.fraction);
                  return InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: isCur ? null : () => _switchEpisode(idx),
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: isCur ? kAccent.withValues(alpha: 0.16) : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: narrow ? 108 : 150,
                            height: narrow ? 61 : 84,
                            child: Stack(fit: StackFit.expand, children: [
                              NetImage(_episodeStills[e.season]?[e.number]?.still ?? e.image ?? _show?.backdrop ?? _show?.image, decodeWidth: 160),
                              if (frac > 0)
                                Positioned(left: 0, right: 0, bottom: 0, child: ProgressBar(frac)),
                            ]),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${e.number}. ${episodeTitle(e.title, e.number, s.ar)}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontWeight: FontWeight.w700, color: isCur ? kAccent : kOnMedia)),
                            if (!isCur && frac > 0 && !(p?.watched ?? false))
                              Text(s.resume, style: const TextStyle(color: kOnMediaMuted, fontSize: 12)),
                            if (isCur)
                              Text(s.ar ? 'قيد المشاهدة' : 'Now playing', style: TextStyle(color: kAccent, fontSize: 12, fontWeight: FontWeight.w700)),
                            if (e.durationSecs != null)
                              Text(s.minutes((e.durationSecs! / 60).round()),
                                  style: const TextStyle(color: kOnMediaMuted, fontSize: 12)),
                          ]),
                        ),
                        if (p?.watched ?? false)
                          Tooltip(
                            message: s.ar ? 'تمت المشاهدة' : 'Watched',
                            child: Icon(Icons.check_circle_rounded, color: kAccent, size: 20),
                          ),
                      ]),
                    ),
                  );
                },
              ),
            ),
        ]),
      ),
    );
  }
}

/// Offers a manual choice before the next episode starts.
class _UpNextCard extends StatelessWidget {
  final PlayRequest next;
  final int secondsLeft;
  final int windowSeconds;
  final VoidCallback onPlay;
  final VoidCallback onCancel;

  const _UpNextCard({
    required this.next,
    required this.secondsLeft,
    this.windowSeconds = 15,
    required this.onPlay,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final fraction = windowSeconds <= 0 ? 0.0 : (secondsLeft / windowSeconds).clamp(0.0, 1.0);
    return Material(
      color: mediaPalette.surface.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(16),
      elevation: 8,
      clipBehavior: Clip.antiAlias,
      child: Directionality(
        textDirection: s.ar ? TextDirection.rtl : TextDirection.ltr,
        child: SizedBox(
          width: (MediaQuery.sizeOf(context).width - 32).clamp(0.0, 360.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Episode still with the countdown ring over it.
              Stack(children: [
                AspectRatio(
                  aspectRatio: 16 / 7,
                  child: NetImage(next.image, decodeWidth: 360),
                ),
                PositionedDirectional(
                  top: 10,
                  end: 10,
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Stack(alignment: Alignment.center, children: [
                      const SizedBox.expand(
                        child: CircularProgressIndicator(
                          value: 1,
                          strokeWidth: 3.5,
                          color: Color(0x40FFFFFF),
                        ),
                      ),
                      SizedBox.expand(
                        child: CircularProgressIndicator(
                          value: fraction,
                          strokeWidth: 3.5,
                          color: kAccent,
                        ),
                      ),
                      Text('$secondsLeft',
                          style: const TextStyle(
                              color: kOnMedia, fontSize: 15, fontWeight: FontWeight.w800)),
                    ]),
                  ),
                ),
              ]),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(s.ar ? 'الحلقة الجاية' : 'Up next',
                        style: TextStyle(color: kAccent, fontSize: 12.5, fontWeight: FontWeight.w800)),
                    Text(next.subtitle ?? next.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 10),
                    Wrap(spacing: 8, runSpacing: 4, children: [
                      FilledButton.icon(
                        onPressed: onPlay,
                        icon: Icon(macIcon(Icons.play_arrow_rounded)),
                        label: Text(s.ar ? 'تشغيل الآن' : 'Play now'),
                      ),
                      TextButton(
                        onPressed: onCancel,
                        child: Text(s.ar ? 'إلغاء التشغيل التلقائي' : 'Cancel autoplay'),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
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

  const _OverlayButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: mediaPalette.surface2.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0x80FFFFFF)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(macIcon(icon), color: kOnMedia),
              SizedBox(width: 10),
              Text(label,
                  style: const TextStyle(
                    color: kOnMedia,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  )),
            ],
          ),
        ),
      ),
    );
  }
}


/// Netflix-style Audio | Subtitles popover: two columns on wide windows,
/// tabs on compact. Rich track labels, subtitle appearance with a live
/// preview line, and a finer speed chip row.
class _TracksPanel extends StatefulWidget {
  final Player player;
  // Panel-local listening: track changes rebuild only this popover,
  // never the whole player screen.
  final ValueNotifier<int> tracksTick;
  final Future<bool> Function(AudioTrack) onAudioTrack;
  final Future<bool> Function(SubtitleTrack) onSubtitleTrack;
  final bool isLive;
  final double? speed;
  final ValueChanged<double> onSpeed;
  final double subScale;
  final ValueChanged<double> onSubScale;
  final bool subBox;
  final ValueChanged<bool> onSubBox;
  final String subColor;
  final ValueChanged<String> onSubColor;
  final int subPos;
  final ValueChanged<int> onSubPos;
  final double subDelay;
  final ValueChanged<double> onSubDelay;
  final VoidCallback? onSearchSubtitles;
  final VoidCallback onClose;

  const _TracksPanel({
    required this.player,
    required this.tracksTick,
    required this.onAudioTrack,
    required this.onSubtitleTrack,
    required this.isLive,
    required this.speed,
    required this.onSpeed,
    required this.subScale,
    required this.onSubScale,
    required this.subBox,
    required this.onSubBox,
    required this.subColor,
    required this.onSubColor,
    required this.subPos,
    required this.onSubPos,
    required this.subDelay,
    required this.onSubDelay,
    required this.onSearchSubtitles,
    required this.onClose,
  });

  @override
  State<_TracksPanel> createState() => _TracksPanelState();
}

class _TracksPanelState extends State<_TracksPanel> {
  /// Row key ('audio:<id>' / 'sub:<id>') whose switch is in flight, and the
  /// last row whose switch failed (inline error under the header).
  String? _busyKey;
  String? _failedKey;

  Future<void> _pick(String key, Future<bool> Function() run) async {
    if (_busyKey != null) return;
    setState(() {
      _busyKey = key;
      _failedKey = null;
    });
    final ok = await run();
    if (!mounted) return;
    setState(() {
      _busyKey = null;
      _failedKey = ok ? null : key;
    });
  }

  static const _langNames = <String, (String, String)>{
    'ara': ('العربية', 'Arabic'), 'ar': ('العربية', 'Arabic'),
    'eng': ('الإنجليزية', 'English'), 'en': ('الإنجليزية', 'English'),
    'fra': ('الفرنسية', 'French'), 'fre': ('الفرنسية', 'French'), 'fr': ('الفرنسية', 'French'),
    'spa': ('الإسبانية', 'Spanish'), 'es': ('الإسبانية', 'Spanish'),
    'deu': ('الألمانية', 'German'), 'ger': ('الألمانية', 'German'), 'de': ('الألمانية', 'German'),
    'ita': ('الإيطالية', 'Italian'), 'it': ('الإيطالية', 'Italian'),
    'por': ('البرتغالية', 'Portuguese'), 'pt': ('البرتغالية', 'Portuguese'),
    'tur': ('التركية', 'Turkish'), 'tr': ('التركية', 'Turkish'),
    'rus': ('الروسية', 'Russian'), 'ru': ('الروسية', 'Russian'),
    'hin': ('الهندية', 'Hindi'), 'hi': ('الهندية', 'Hindi'),
    'urd': ('الأردية', 'Urdu'), 'ur': ('الأردية', 'Urdu'),
    'jpn': ('اليابانية', 'Japanese'), 'ja': ('اليابانية', 'Japanese'),
    'kor': ('الكورية', 'Korean'), 'ko': ('الكورية', 'Korean'),
    'zho': ('الصينية', 'Chinese'), 'chi': ('الصينية', 'Chinese'), 'zh': ('الصينية', 'Chinese'),
    'nld': ('الهولندية', 'Dutch'), 'dut': ('الهولندية', 'Dutch'),
    'pol': ('البولندية', 'Polish'), 'swe': ('السويدية', 'Swedish'),
    'fas': ('الفارسية', 'Persian'), 'per': ('الفارسية', 'Persian'), 'fa': ('الفارسية', 'Persian'),
    'heb': ('العبرية', 'Hebrew'), 'ell': ('اليونانية', 'Greek'), 'gre': ('اليونانية', 'Greek'),
  };

  /// Language name + badges (codec / channels / forced / SDH) parsed from
  /// the track title/language metadata mpv exposes through media_kit.
  ({String name, List<String> badges}) _richLabel(String id, String? title, String? lang, bool ar) {
    if (id == 'no') return (name: ar ? 'بدون ترجمة' : 'Off', badges: const []);
    if (id == 'auto') return (name: ar ? 'تلقائي' : 'Auto', badges: const []);
    final hay = '${title ?? ''} ${lang ?? ''}'.toLowerCase();
    final badges = <String>[
      for (final b in const ['7.1', '5.1', '2.0'])
        if (hay.contains(b)) b,
      for (final b in const ['eac3', 'ac3', 'dts', 'aac', 'mp3', 'flac', 'opus', 'truehd', 'atmos'])
        if (hay.contains(b)) b.toUpperCase(),
      if (hay.contains('forced')) ar ? 'إجبارية' : 'FORCED',
      if (hay.contains('sdh') || hay.contains(' cc') || hay.contains('[cc]')) 'SDH',
      if (hay.contains('default')) ar ? 'افتراضي' : 'DEFAULT',
    ];
    final langName = lang == null ? null : _langNames[lang.toLowerCase()];
    final cleanTitle = (title ?? '')
        .replaceAll(RegExp(r'\b(forced|sdh|default|eac3|ac3|dts|aac|mp3|flac|opus|truehd|atmos|7\.1|5\.1|2\.0)\b',
            caseSensitive: false), '')
        .replaceAll(RegExp(r'[\[\](){}|·\-–—]+\s*$'), '')
        .trim();
    final name = langName != null
        ? (ar ? langName.$1 : langName.$2)
        : cleanTitle.isNotEmpty
            ? cleanTitle
            : (lang != null && lang.isNotEmpty ? lang.toUpperCase() : '#$id');
    return (name: name, badges: badges);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: widget.tracksTick,
        builder: (context, _, __) => _buildPanel(context),
      );

  Widget _buildPanel(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;
    final tracks = widget.player.state.tracks;
    final current = widget.player.state.track;
    final audio = tracks.audio.where((t) => t.id != 'no').toList();
    final subs = tracks.subtitle;
    final wide = MediaQuery.sizeOf(context).width >= 760;

    Widget label(String t) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(t,
              style: const TextStyle(color: kOnMediaMuted, fontSize: 13, fontWeight: FontWeight.w700)),
        );

    Widget option(({String name, List<String> badges}) rich, bool selected, String key,
            Future<bool> Function() run) =>
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: selected || _busyKey != null ? null : () => _pick(key, run),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
            child: Row(children: [
              if (_busyKey == key)
                SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2, color: kAccent))
              else if (_failedKey == key)
                const Icon(Icons.error_outline_rounded, size: 18, color: Color(0xFFE4574D))
              else
                Icon(selected ? Icons.radio_button_checked : Icons.radio_button_off,
                    size: 18, color: selected ? kAccent : kOnMediaMuted),
              const SizedBox(width: 10),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(rich.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? kOnMedia : null)),
                    for (final b in rich.badges)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(b,
                            textDirection: TextDirection.ltr,
                            style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700)),
                      ),
                  ],
                ),
              ),
            ]),
          ),
        );

    Widget stepper(String title, String value, VoidCallback minus, VoidCallback plus, VoidCallback reset) =>
        Row(children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 13.5))),
          IconButton(onPressed: minus, icon: const Icon(Icons.remove_rounded, size: 19)),
          SizedBox(
            width: 64,
            child: Text(value,
                textAlign: TextAlign.center,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
          IconButton(onPressed: plus, icon: const Icon(Icons.add_rounded, size: 19)),
          TextButton(onPressed: reset, child: Text(ar ? 'صفر' : 'Reset')),
        ]);

    final audioCol = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      label(ar ? 'الصوت' : 'Audio'),
      if (audio.isEmpty)
        Text(ar ? 'مفيش مسارات صوت تانية' : 'No other audio tracks',
            style: const TextStyle(color: kOnMediaMuted, fontSize: 13))
      else
        for (final t in audio)
          option(_richLabel(t.id, t.title, t.language, ar), current.audio.id == t.id,
              'audio:${t.id}', () => widget.onAudioTrack(t)),
    ]);

    final subsCol = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      label(ar ? 'الترجمة' : 'Subtitles'),
      if (subs.length <= 1 && widget.onSearchSubtitles == null)
        Text(ar ? 'مفيش ترجمة متاحة' : 'No subtitles available',
            style: const TextStyle(color: kOnMediaMuted, fontSize: 13)),
      for (final t in subs)
        option(_richLabel(t.id, t.title, t.language, ar), current.subtitle.id == t.id,
            'sub:${t.id}', () => widget.onSubtitleTrack(t)),
      if (widget.onSearchSubtitles != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: widget.onSearchSubtitles,
            icon: const Icon(Icons.travel_explore_rounded, size: 18),
            label: Text(ar ? 'دوّر على ترجمة أونلاين' : 'Search subtitles online'),
          ),
        ),
      label(ar ? 'شكل الترجمة' : 'Subtitle appearance'),
      // Live preview line in the chosen style.
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF101216),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: widget.subBox
                ? BoxDecoration(color: const Color(0x9E000000), borderRadius: BorderRadius.circular(4))
                : null,
            child: Text(
              ar ? 'دي شكل الترجمة على الشاشة' : 'This is how subtitles look',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: widget.subColor == 'yellow' ? const Color(0xFFFFFF00) : Colors.white,
                fontSize: 15 * widget.subScale.clamp(0.7, 1.6),
                fontWeight: FontWeight.w600,
                shadows: widget.subBox
                    ? null
                    : const [Shadow(color: Colors.black, blurRadius: 4, offset: Offset(1, 1))],
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Row(children: [
        const Icon(Icons.text_fields_rounded, size: 20, color: kOnMediaMuted),
        Expanded(
          child: Slider(
            value: widget.subScale.clamp(0.5, 2.5).toDouble(),
            min: 0.5,
            max: 2.5,
            divisions: 20,
            activeColor: kAccent,
            onChanged: widget.onSubScale,
          ),
        ),
        SizedBox(width: 44, child: Text('${(widget.subScale * 100).round()}%')),
      ]),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(ar ? 'خلفية سودا ورا الترجمة' : 'Background box', style: const TextStyle(fontSize: 13.5)),
        value: widget.subBox,
        activeColor: kAccent,
        onChanged: widget.onSubBox,
      ),
      Row(children: [
        Expanded(child: Text(ar ? 'لون الترجمة' : 'Subtitle color', style: const TextStyle(fontSize: 13.5))),
        for (final (value, color, name) in [
          ('white', Colors.white, ar ? 'أبيض' : 'White'),
          ('yellow', const Color(0xFFFFFF00), ar ? 'أصفر' : 'Yellow'),
        ])
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 8),
            child: ChoiceChip(
              avatar: CircleAvatar(backgroundColor: color, radius: 7),
              label: Text(name),
              selected: widget.subColor == value,
              showCheckmark: false,
              selectedColor: kAccent,
              backgroundColor: Colors.white.withValues(alpha: 0.08),
              side: BorderSide.none,
              onSelected: (_) => widget.onSubColor(value),
            ),
          ),
      ]),
      stepper(
        ar ? 'مكان الترجمة (أعلى/أسفل)' : 'Subtitle position',
        '${widget.subPos}%',
        () => widget.onSubPos(widget.subPos - 5),
        () => widget.onSubPos(widget.subPos + 5),
        () => widget.onSubPos(100),
      ),
      stepper(
        ar ? 'تأخير الترجمة' : 'Subtitle delay',
        '${widget.subDelay >= 0 ? '+' : ''}${widget.subDelay.toStringAsFixed(1)} s',
        () => widget.onSubDelay(widget.subDelay - 0.1),
        () => widget.onSubDelay(widget.subDelay + 0.1),
        () => widget.onSubDelay(0),
      ),
    ]);

    return Directionality(
      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        width: (MediaQuery.sizeOf(context).width - 48).clamp(0.0, wide ? 640.0 : 360.0),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        decoration: BoxDecoration(
          color: mediaPalette.surface.withValues(alpha: 0.96),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: mediaPalette.stroke),
          boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24)],
        ),
        child: ListView(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          children: [
            Row(children: [
              Text(ar ? 'الصوت والترجمة' : 'Audio & subtitles',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const Spacer(),
              IconButton(onPressed: widget.onClose, icon: const Icon(Icons.close_rounded)),
            ]),
            if (_failedKey != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                    ar ? 'معرفناش نبدّل المسار، جرّب تاني' : "Couldn't switch track — try again",
                    style: const TextStyle(color: Color(0xFFE4574D), fontSize: 12.5)),
              ),
            if (wide)
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: audioCol),
                const SizedBox(width: 24),
                Expanded(child: subsCol),
              ])
            else
              DefaultTabController(
                length: 2,
                child: Column(children: [
                  TabBar(
                    labelColor: kOnMedia,
                    unselectedLabelColor: kOnMediaMuted,
                    indicatorColor: kAccent,
                    tabs: [
                      Tab(text: ar ? 'الصوت' : 'Audio'),
                      Tab(text: ar ? 'الترجمة' : 'Subtitles'),
                    ],
                  ),
                  SizedBox(
                    height: 420,
                    child: TabBarView(children: [
                      ListView(children: [audioCol]),
                      ListView(children: [subsCol]),
                    ]),
                  ),
                ]),
              ),
            if (widget.speed case final rate?) ...[
              label(ar ? 'سرعة التشغيل' : 'Playback speed'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final v in const [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0])
                    ChoiceChip(
                      label: Text(v == 1.0 ? (ar ? 'عادية' : 'Normal') : '${v}×',
                          textDirection: TextDirection.ltr),
                      selected: rate == v,
                      showCheckmark: false,
                      selectedColor: kAccent,
                      backgroundColor: Colors.white.withValues(alpha: 0.08),
                      side: BorderSide.none,
                      onSelected: (_) => widget.onSpeed(v),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Tune panel: picture & sound advanced controls (audio/subtitle tracks
/// live in [_TracksPanel] now).
class _ControlsPanel extends StatelessWidget {
  // Panel-local listening: volume changes rebuild only this row,
  // never the whole player screen.
  final ValueNotifier<double> volumeListenable;
  final double brightness;
  final ValueChanged<double> onVolume;
  final ValueChanged<double> onBrightness;
  final VoidCallback onClose;
  final VoidCallback onPictureSize;
  final VoidCallback? onPictureInPicture;
  final double audioDelay;
  final ValueChanged<double> onAudioDelay;
  final Player player;
  final bool nightAudio;
  final ValueChanged<bool> onNightAudio;
  final bool deinterlace;
  final ValueChanged<bool> onDeinterlace;
  final VoidCallback? onMarkIntroStart;
  final VoidCallback? onMarkIntroEnd;
  final VoidCallback? onMarkCredits;
  final VoidCallback? onClearMarks;
  final int sleepMinutes;
  final ValueChanged<int> onSleepTimer;
  final VoidCallback onCopyStreamUrl;

  const _ControlsPanel({
    required this.volumeListenable,
    required this.brightness,
    required this.onPictureSize,
    required this.onPictureInPicture,
    required this.audioDelay,
    required this.onAudioDelay,
    required this.player,
    required this.nightAudio,
    required this.onNightAudio,
    required this.deinterlace,
    required this.onDeinterlace,
    this.onMarkIntroStart,
    this.onMarkIntroEnd,
    this.onMarkCredits,
    this.onClearMarks,
    required this.sleepMinutes,
    required this.onSleepTimer,
    required this.onCopyStreamUrl,
    required this.onVolume,
    required this.onBrightness,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final s = S.of(context);
    final ar = s.ar;

    Widget label(String t) => Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(t,
              style: const TextStyle(color: kOnMediaMuted, fontSize: 13, fontWeight: FontWeight.w700)),
        );

    return Directionality(
      textDirection: ar ? TextDirection.rtl : TextDirection.ltr,
      child: Container(
        width: (MediaQuery.sizeOf(context).width - 48).clamp(0.0, 320.0),
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        decoration: BoxDecoration(
          color: mediaPalette.surface.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: mediaPalette.stroke),
          boxShadow: const [BoxShadow(color: Color(0x99000000), blurRadius: 24)],
        ),
        child: ListView(
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          children: [
            Row(children: [
              Text(ar ? 'إعدادات الصورة والصوت' : 'Picture & sound',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const Spacer(),
              IconButton(onPressed: onClose, icon: const Icon(Icons.close_rounded)),
            ]),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.aspect_ratio_rounded),
              title: Text(ar ? 'تغيير حجم الصورة' : 'Change picture size'),
              onTap: onPictureSize,
            ),
            if (onPictureInPicture != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.picture_in_picture_alt_rounded),
                title: Text(ar ? 'صورة داخل صورة' : 'Picture in picture'),
                onTap: onPictureInPicture,
              ),
            label(ar ? 'مستوى الصوت' : 'Volume'),
            ValueListenableBuilder<double>(
              valueListenable: volumeListenable,
              builder: (_, volume, __) => Row(children: [
                IconButton(
                  onPressed: () => onVolume(volume > 0 ? 0 : 100),
                  icon: Icon(volume == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded),
                ),
                Expanded(
                  child: Slider(
                    value: volume.clamp(0, 200).toDouble(),
                    max: 200,
                    activeColor: volume > 100 ? const Color(0xFFFF8A3D) : kAccent,
                    onChanged: onVolume,
                  ),
                ),
                SizedBox(width: 44, child: Text('${volume.round()}%')),
              ]),
            ),
            label(ar ? 'الإضاءة' : 'Brightness'),
            Row(children: [
              IconButton(
                onPressed: () => onBrightness(0),
                tooltip: ar ? 'إعادة ضبط' : 'Reset',
                icon: const Icon(Icons.brightness_6_rounded),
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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.nights_stay_rounded),
              title: Text(ar ? 'الوضع الليلي' : 'Night mode'),
              subtitle: Text(ar ? 'يوطّي الأصوات العالية ويعلّي الكلام الواطي' : 'Evens out loud scenes and quiet dialogue'),
              value: nightAudio,
              onChanged: onNightAudio,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              secondary: const Icon(Icons.blur_linear_rounded),
              title: Text(ar ? 'تنعيم القنوات المتقطعة' : 'Deinterlace'),
              subtitle: Text(ar ? 'لو الصورة فيها خطوط وقت الحركة' : 'For channels that show lines on motion'),
              value: deinterlace,
              onChanged: onDeinterlace,
            ),
            _AudioOutputPicker(player: player, ar: ar),
            label(ar ? 'تأخير الصوت (لو الصوت مش مظبوط مع الصورة)' : 'Audio delay (lip-sync)'),
            Row(children: [
              IconButton(onPressed: () => onAudioDelay(audioDelay - 0.1), icon: const Icon(Icons.remove_rounded)),
              Expanded(
                child: Center(
                  child: Text('${audioDelay >= 0 ? '+' : ''}${audioDelay.toStringAsFixed(1)} s',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ),
              IconButton(onPressed: () => onAudioDelay(audioDelay + 0.1), icon: const Icon(Icons.add_rounded)),
              TextButton(onPressed: () => onAudioDelay(0), child: Text(ar ? 'صفر' : 'Reset')),
            ]),
            if (onMarkIntroEnd != null) ...[
              label(ar ? 'تحديد المقدمة والتتر (لكل حلقات المسلسل)' : 'Mark intro & credits (whole show)'),
              Wrap(spacing: 6, runSpacing: 6, children: [
                ActionChip(
                  avatar: const Icon(Icons.first_page_rounded, size: 18),
                  label: Text(ar ? 'المقدمة بتبدأ هنا' : 'Intro starts here'),
                  onPressed: onMarkIntroStart,
                ),
                ActionChip(
                  avatar: const Icon(Icons.last_page_rounded, size: 18),
                  label: Text(ar ? 'المقدمة بتخلص هنا' : 'Intro ends here'),
                  onPressed: onMarkIntroEnd,
                ),
                ActionChip(
                  avatar: const Icon(Icons.subtitles_off_rounded, size: 18),
                  label: Text(ar ? 'التتر بيبدأ هنا' : 'Credits start here'),
                  onPressed: onMarkCredits,
                ),
                if (onClearMarks != null)
                  ActionChip(
                    avatar: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: Text(ar ? 'امسح التحديد' : 'Clear marks'),
                    onPressed: onClearMarks,
                  ),
              ]),
            ],
            label(ar ? 'مؤقت النوم' : 'Sleep timer'),
            Wrap(spacing: 6, children: [
              for (final m in const [0, 15, 30, 45, 60])
                ChoiceChip(
                  label: Text(m == 0 ? (ar ? 'مقفول' : 'Off') : '$m'),
                  selected: sleepMinutes == m,
                  onSelected: (_) => onSleepTimer(m),
                ),
            ]),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.link_rounded),
              title: Text(ar ? 'انسخ رابط الستريم' : 'Copy stream URL'),
              onTap: onCopyStreamUrl,
            ),
          ],
        ),
      ),
    );
  }
}

/// Speaker / headphones picker (AirPods, HDMI, external DAC...). Hidden
/// when mpv reports only the automatic device.
class _AudioOutputPicker extends StatelessWidget {
  final Player player;
  final bool ar;
  const _AudioOutputPicker({required this.player, required this.ar});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<AudioDevice>>(
      stream: player.stream.audioDevices,
      initialData: player.state.audioDevices,
      builder: (context, snap) {
        final devices = (snap.data ?? const <AudioDevice>[]).where((d) => d.name != 'auto').toList();
        if (devices.length < 2) return const SizedBox.shrink();
        return StreamBuilder<AudioDevice>(
          stream: player.stream.audioDevice,
          initialData: player.state.audioDevice,
          builder: (context, cur) {
            final current = cur.data?.name ?? 'auto';
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.speaker_rounded),
              title: Text(ar ? 'طلّع الصوت من' : 'Play sound on'),
              trailing: DropdownButton<String>(
                value: devices.any((d) => d.name == current) ? current : 'auto',
                underline: const SizedBox.shrink(),
                items: [
                  DropdownMenuItem(value: 'auto', child: Text(ar ? 'تلقائي' : 'Automatic')),
                  for (final d in devices)
                    DropdownMenuItem(
                      value: d.name,
                      child: SizedBox(
                        width: 140,
                        child: Text(audioDeviceLabel(d), overflow: TextOverflow.ellipsis),
                      ),
                    ),
                ],
                onChanged: (name) {
                  if (name == null) return;
                  player.setAudioDevice(name == 'auto'
                      ? AudioDevice.auto()
                      : devices.firstWhere((d) => d.name == name));
                },
              ),
            );
          },
        );
      },
    );
  }
}

/// The copy to try after [currentId] fails: the best one below its
/// quality (and true), else any other copy (and false), else null.
(MediaItem?, bool) fallbackCopy(List<MediaItem> copies, int currentId) {
  final cur = copies.where((c) => c.id == currentId).firstOrNull;
  final others = copies.where((c) => c.id != currentId).toList();
  if (others.isEmpty) return (null, false);
  if (cur != null) {
    final lower = others.where((c) => c.quality < cur.quality).toList()
      ..sort((a, b) => b.quality.compareTo(a.quality));
    if (lower.isNotEmpty) return (lower.first, true);
  }
  return (others.first, false);
}

/// Small "FHD ▾" chip in the player's top bar for channels with several
/// qualities.
class _QualityChip extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  const _QualityChip({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.14),
      shape: StadiumBorder(side: BorderSide(color: Colors.white.withValues(alpha: 0.25))),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(label, style: const TextStyle(color: kOnMedia, fontWeight: FontWeight.w700, fontSize: 12.5)),
            const Icon(Icons.arrow_drop_down_rounded, color: kOnMedia, size: 18),
          ]),
        ),
      ),
    );
  }
}

/// One transient feedback event (play pulse, seek ripple, level bar).
class _Feedback {
  final IconData icon;
  final String? label;
  final double? level; // 0..1 bar under the icon
  final Alignment align;
  final bool ripple;
  const _Feedback({required this.icon, this.label, this.level, this.align = Alignment.center, this.ripple = false});
}

/// Netflix-style transient feedback. Listens to a ValueNotifier so it
/// rebuilds alone; respects reduced-motion (no scale/ripple animation).
class _FeedbackLayer extends StatelessWidget {
  final ValueNotifier<_Feedback?> feedback;
  const _FeedbackLayer(this.feedback);

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return ValueListenableBuilder<_Feedback?>(
      valueListenable: feedback,
      builder: (context, f, _) {
        if (f == null) return const SizedBox.shrink();
        final core = Container(
          padding: EdgeInsets.symmetric(horizontal: f.level != null ? 22 : 18, vertical: 16),
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            shape: f.level != null || f.label != null ? BoxShape.rectangle : BoxShape.circle,
            borderRadius: f.level != null || f.label != null ? BorderRadius.circular(18) : null,
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(macIcon(f.icon), size: 52, color: kOnMedia),
            if (f.label != null) ...[
              const SizedBox(height: 4),
              Text(f.label!,
                  style: const TextStyle(color: kOnMedia, fontSize: 17, fontWeight: FontWeight.w800)),
            ],
            if (f.level != null) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: 130,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: f.level,
                    minHeight: 5,
                    backgroundColor: Colors.white.withValues(alpha: 0.25),
                    color: kAccent,
                  ),
                ),
              ),
            ],
          ]),
        );
        return Align(
          alignment: f.align,
          child: reduced
              ? core
              : TweenAnimationBuilder<double>(
                  // Keyed by identity so repeated seeks re-pulse.
                  key: ValueKey(identityHashCode(f)),
                  tween: Tween(begin: 0.0, end: 1.0),
                  duration: const Duration(milliseconds: 420),
                  curve: Curves.easeOut,
                  builder: (_, v, child) => Opacity(
                    opacity: v < 0.25 ? v / 0.25 : 1 - ((v - 0.25) / 0.75) * 0.35,
                    child: Transform.scale(scale: 0.82 + 0.18 * v, child: child),
                  ),
                  child: f.ripple
                      ? Stack(alignment: Alignment.center, children: [
                          TweenAnimationBuilder<double>(
                            key: ValueKey(('ripple', identityHashCode(f))),
                            tween: Tween(begin: 0.0, end: 1.0),
                            duration: const Duration(milliseconds: 550),
                            curve: Curves.easeOut,
                            builder: (_, v, __) => Container(
                              width: 90 + 130 * v,
                              height: 90 + 130 * v,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.35 * (1 - v)), width: 2),
                              ),
                            ),
                          ),
                          core,
                        ])
                      : core,
                ),
        );
      },
    );
  }
}

/// Volume icon with a hover-expanding slider (always expanded on touch).
class _VolumeControl extends StatefulWidget {
  final double volume;
  final bool expandAlways;
  // Compact chrome: never expand the slider (hover or touch), or the
  // bottom row overflows. Volume stays adjustable in the tune panel.
  final bool collapseSlider;
  final String muteTip;
  final VoidCallback onMute;
  final ValueChanged<double> onChanged;
  const _VolumeControl({
    required this.volume,
    required this.expandAlways,
    this.collapseSlider = false,
    required this.muteTip,
    required this.onMute,
    required this.onChanged,
  });

  @override
  State<_VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<_VolumeControl> {
  bool _hover = false;
  // Local value so dragging is smooth without rebuilding the player;
  // external changes (keys, mute) sync in when not dragging.
  late double _value = widget.volume.clamp(0, 100).toDouble();
  bool _dragging = false;

  @override
  void didUpdateWidget(_VolumeControl old) {
    super.didUpdateWidget(old);
    if (!_dragging) _value = widget.volume.clamp(0, 100).toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final expanded = !widget.collapseSlider && (widget.expandAlways || _hover);
    final reduced = MediaQuery.disableAnimationsOf(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: widget.muteTip,
          style: IconButton.styleFrom(
            backgroundColor: Colors.white.withValues(alpha: 0.08),
            foregroundColor: kOnMedia,
            minimumSize: const Size(44, 44),
          ),
          onPressed: widget.onMute,
          iconSize: 28,
          icon: Icon(macIcon(widget.volume == 0
              ? Icons.volume_off_rounded
              : widget.volume < 50
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded), color: kOnMedia),
        ),
        AnimatedContainer(
          duration: reduced ? Duration.zero : const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          width: expanded ? 96 : 0,
          child: expanded
              ? SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3.5,
                    activeTrackColor: kAccent,
                    inactiveTrackColor: const Color(0x40FFFFFF),
                    thumbColor: kOnMedia,
                    overlayColor: kAccent.withValues(alpha: 0.2),
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                  ),
                  child: Slider(
                    value: _value,
                    max: 100,
                    onChangeStart: (_) => _dragging = true,
                    onChangeEnd: (_) => _dragging = false,
                    onChanged: (v) {
                      setState(() => _value = v);
                      widget.onChanged(v);
                    },
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ]),
    );
  }
}

/// Playback-speed button + menu (bottom-right cluster).
class _SpeedButton extends StatelessWidget {
  final double speed;
  final bool ar;
  final ValueChanged<double> onSpeed;
  const _SpeedButton({required this.speed, required this.ar, required this.onSpeed});

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<double>(
      tooltip: ar ? 'سرعة التشغيل' : 'Playback speed',
      initialValue: speed,
      onSelected: onSpeed,
      color: mediaPalette.surface,
      itemBuilder: (_) => [
        for (final v in const [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0])
          PopupMenuItem(
            value: v,
            child: Row(children: [
              Icon(v == speed ? Icons.radio_button_checked : Icons.radio_button_off,
                  size: 17, color: v == speed ? kAccent : kOnMediaMuted),
              const SizedBox(width: 10),
              Text(v == 1.0 ? (ar ? 'عادية (1×)' : 'Normal (1×)') : '$v×'),
            ]),
          ),
      ],
      child: Container(
        constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(22),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Text(
          speed == 1.0 ? '1×' : '$speed×',
          style: TextStyle(
              color: speed == 1.0 ? kOnMedia : kAccent, fontSize: 15, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

/// Painted seek track: inactive, shaded intro/credits regions, buffered,
/// played, chapter ticks, thumb.
class _SeekBarPainter extends CustomPainter {
  final double value;
  final double buffer;
  final double trackHeight;
  final Color accent;
  final List<double> chapterFractions;
  final (double, double)? introRange;
  final (double, double)? creditsRange;
  final bool showThumb;

  const _SeekBarPainter({
    required this.value,
    required this.buffer,
    required this.trackHeight,
    required this.accent,
    required this.chapterFractions,
    required this.introRange,
    required this.creditsRange,
    required this.showThumb,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final r = Radius.circular(trackHeight / 2);
    RRect track(double from, double to, [double? height]) {
      final h = height ?? trackHeight;
      return RRect.fromRectAndRadius(
        Rect.fromLTRB(size.width * from.clamp(0.0, 1.0), cy - h / 2,
            size.width * to.clamp(0.0, 1.0), cy + h / 2),
        r,
      );
    }

    canvas.drawRRect(track(0, 1), Paint()..color = const Color(0x40FFFFFF));
    // Intro / credits regions get a soft accent wash under everything else.
    final wash = Paint()..color = accent.withValues(alpha: 0.35);
    if (introRange != null) canvas.drawRRect(track(introRange!.$1, introRange!.$2), wash);
    if (creditsRange != null) canvas.drawRRect(track(creditsRange!.$1, creditsRange!.$2), wash);
    if (buffer > 0) {
      canvas.drawRRect(track(0, buffer), Paint()..color = const Color(0x80FFFFFF));
    }
    if (value > 0) {
      canvas.drawRRect(track(0, value), Paint()..color = accent);
    }
    // Chapter ticks cut through the track.
    final tick = Paint()..color = const Color(0xE6000000);
    for (final f in chapterFractions) {
      if (f <= 0.001 || f >= 0.999) continue;
      final x = size.width * f;
      canvas.drawRect(
          Rect.fromLTRB(x - 1, cy - trackHeight / 2, x + 1, cy + trackHeight / 2), tick);
    }
    if (showThumb) {
      final center = Offset(size.width * value.clamp(0.0, 1.0), cy);
      canvas.drawCircle(center, 8, Paint()..color = accent);
      canvas.drawCircle(
          center,
          8,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.85)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6);
    }
  }

  @override
  bool shouldRepaint(_SeekBarPainter old) =>
      value != old.value ||
      buffer != old.buffer ||
      trackHeight != old.trackHeight ||
      accent != old.accent ||
      showThumb != old.showThumb ||
      introRange != old.introRange ||
      creditsRange != old.creditsRange ||
      chapterFractions.length != old.chapterFractions.length;
}

/// True when an mpv/ffmpeg error reads like a dropped connection rather
/// than a missing or refused file.
bool isNetworkPlaybackError(String err) {
  final e = err.toLowerCase();
  if (['403', '401', '404', 'forbidden', 'unauthorized', 'not found'].any(e.contains)) return false;
  return ['timeout', 'timed out', 'connection', 'network', 'resolve', 'dns', 'unreachable', 'reset by peer']
      .any(e.contains);
}

/// Index of the track that matches a remembered choice: same language and
/// title first, then the same language, then the same title. Null when
/// nothing matches (the episode keeps mpv's own pick).
int? matchTrack(List<({String id, String? title, String? language})> tracks,
    {String? language, String? title}) {
  String? norm(String? v) {
    final t = v?.trim().toLowerCase();
    return t == null || t.isEmpty ? null : t;
  }

  final l = norm(language), ti = norm(title);
  if (l == null && ti == null) return null;
  int? find(bool Function(({String id, String? title, String? language})) test) {
    final i = tracks.indexWhere(test);
    return i < 0 ? null : i;
  }

  if (l != null && ti != null) {
    final both = find((t) => norm(t.language) == l && norm(t.title) == ti);
    if (both != null) return both;
  }
  if (l != null) {
    final byLang = find((t) => norm(t.language) == l);
    if (byLang != null) return byLang;
  }
  if (ti != null) return find((t) => norm(t.title) == ti);
  return null;
}

/// mpv audio filter for night mode: dynamic normalisation (cheap, no
/// look-ahead latency worth noticing) so explosions and whispers sit closer.
const String nightAudioFilter = 'lavfi=[dynaudnorm=f=250:g=15:p=0.9]';

/// Readable name for an mpv audio device: its description, without mpv's
/// backend prefix ("coreaudio/...") when there is no description.
String audioDeviceLabel(AudioDevice d) {
  final desc = d.description.trim();
  if (desc.isNotEmpty) return desc;
  final slash = d.name.indexOf('/');
  return slash >= 0 ? d.name.substring(slash + 1) : d.name;
}
