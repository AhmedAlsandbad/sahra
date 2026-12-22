import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// A small, muted second player for seek thumbnails and channel previews.
///
/// It opens lazily on first use and closes itself after [idle] without
/// activity, so it holds a provider connection only while it is on screen.
class PreviewPlayer {
  // Default idle is the seek thumbnail's: 5s after hover ends is plenty to
  // reuse the connection for another hover, without holding a provider
  // slot for 12s. Guide/detail previews pass their own longer idle.
  PreviewPlayer({this.idle = const Duration(seconds: 5), this.width = 480});

  final Duration idle;

  /// Decode width cap: previews render in a thumbnail or a header strip,
  /// so decoding full HD/4K frames for them is wasted work. The details
  /// header passes a larger width than seek/guide thumbnails.
  final int width;
  Player? _player;
  VideoController? _controller;
  String? _url;
  Timer? _idleTimer;
  Timer? _seekDebounce;
  Future<void>? _opening;
  final ValueNotifier<bool> ready = ValueNotifier(false);

  /// Bumped by every open/close/dispose request. An in-flight open checks
  /// it after every await: a superseded player is disposed instead of
  /// being left playing (or flipping [ready]) behind the newer request.
  int _generation = 0;
  bool _disposed = false;

  /// Open/close run one at a time, in request order, so a close issued
  /// while an open is still setting properties cannot dispose the player
  /// out from under it and then have the open resurrect it.
  Future<void> _queue = Future<void>.value();

  VideoController? get controller => _controller;
  bool get isOpen => _player != null;

  Future<void> _enqueue(Future<void> Function() op) {
    final result = _queue.then((_) => op());
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  bool _isCurrent(int generation, Player p) =>
      !_disposed && generation == _generation && identical(_player, p);

  void _setReady(bool value) {
    if (!_disposed) ready.value = value;
  }

  /// Opens [url] muted. Live streams play; VOD stays paused for seeking,
  /// unless [start] is given: then it plays from there (a silent preview).
  Future<void> open(String url, {bool live = false, Duration? start}) {
    if (_disposed) return Future<void>.value();
    touch();
    final generation = ++_generation;
    final result = _enqueue(() => _open(url, live: live, start: start, generation: generation));
    _opening = result;
    unawaited(result.then<void>((_) {
      if (identical(_opening, result)) _opening = null;
    }, onError: (Object _) {
      if (identical(_opening, result)) _opening = null;
    }));
    return result;
  }

  Future<void> _open(String url,
      {required bool live, required Duration? start, required int generation}) async {
    // Superseded before it even started: the newer request owns the state.
    if (_disposed || generation != _generation) return;
    if (_url == url && _player != null) {
      touch();
      return;
    }
    await _closeInternal();
    if (_disposed || generation != _generation) return;
    final p = Player(configuration: PlayerConfiguration(bufferSize: 8 * 1024 * 1024));
    _player = p;
    _controller = VideoController(p);
    _url = url;
    _setReady(false);

    /// Disposes [p] if this open lost the race; true when it did.
    Future<bool> abandonIfSuperseded() async {
      if (_isCurrent(generation, p)) return false;
      if (identical(_player, p)) {
        _player = null;
        _controller = null;
        _url = null;
        _setReady(false);
      }
      try {
        await p.dispose();
      } catch (_) {}
      return true;
    }

    try {
      try {
        await p.setVolume(0);
      } catch (_) {}
      if (await abandonIfSuperseded()) return;
      try {
        final dynamic native = p.platform;
        for (final e in <String, String>{
          'aid': 'no',
          'sid': 'no',
          'hwdec': 'auto-safe',
          // Downscale before the frame reaches the texture: a 480px-wide
          // thumbnail doesn't need 1080p/4K frames uploaded and composited.
          'vf': 'scale=$width:-2',
          'hr-seek': 'no',
          'cache-secs': live ? '4' : '2',
          'demuxer-max-bytes': '8MiB',
          'demuxer-max-back-bytes': '2MiB',
          'demuxer-readahead-secs': '2',
          'scale': 'bilinear',
          'dscale': 'bilinear',
          if (start != null) 'start': '${start.inSeconds}',
        }.entries) {
          try {
            await native.setProperty(e.key, e.value);
          } catch (_) {}
          if (await abandonIfSuperseded()) return;
        }
      } catch (_) {}
      if (await abandonIfSuperseded()) return;
      await p.open(Media(url), play: live || start != null);
      if (await abandonIfSuperseded()) return;
      _setReady(true);
      touch();
    } catch (_) {
      if (_isCurrent(generation, p)) {
        await _closeInternal();
      } else {
        await abandonIfSuperseded();
      }
    }
  }

  /// Seeks the paused preview, debounced so dragging doesn't flood the server.
  void seek(Duration at) {
    if (_disposed) return;
    touch();
    _seekDebounce?.cancel();
    final generation = _generation;
    _seekDebounce = Timer(const Duration(milliseconds: 140), () async {
      final p = _player;
      if (p == null || _disposed || generation != _generation) return;
      try {
        await _opening;
        if (_isCurrent(generation, p)) await p.seek(at);
      } catch (_) {}
    });
  }

  /// Keeps the preview (and its provider connection) alive for another
  /// [idle] window. The guide calls this while its preview tile is on
  /// screen so the tile never expires under the user's cursor.
  void touch() {
    if (_disposed) return;
    _idleTimer?.cancel();
    _idleTimer = Timer(idle, () {
      if (!_disposed) unawaited(close());
    });
  }

  Future<void> close() {
    // Bump now, not when the queued close runs, so an in-flight open
    // abandons (and disposes) its player at its next await.
    _generation++;
    return _enqueue(_closeInternal);
  }

  Future<void> _closeInternal() async {
    _idleTimer?.cancel();
    _seekDebounce?.cancel();
    final p = _player;
    _player = null;
    _controller = null;
    _url = null;
    _setReady(false);
    if (p != null) {
      try {
        await p.dispose();
      } catch (_) {}
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _idleTimer?.cancel();
    _seekDebounce?.cancel();
    // Drain first: disposing [ready] while a queued open/close may still
    // touch it would throw. _setReady is already guarded; this also keeps
    // listeners alive until the player is actually gone.
    unawaited(_enqueue(_closeInternal).then<void>((_) => ready.dispose(),
        onError: (Object _) => ready.dispose()));
  }
}

/// The video of a [PreviewPlayer], or [placeholder] until its first frame.
class PreviewVideo extends StatelessWidget {
  final PreviewPlayer preview;
  final Widget placeholder;
  const PreviewVideo({super.key, required this.preview, this.placeholder = const SizedBox.shrink()});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: preview.ready,
      builder: (context, ready, _) {
        final c = preview.controller;
        if (!ready || c == null) return placeholder;
        return Video(controller: c, controls: NoVideoControls, fill: Colors.black);
      },
    );
  }
}

/// A silent Netflix-style preview for a title page: starts a short muted
/// clip of the title itself after a pause, plays it once, and stops when the
/// page is covered or the user presses Play.
class DetailPreview {
  DetailPreview({required this.isCurrent, this.length = const Duration(seconds: 60)});

  /// Whether the page is the visible route. There is no RouteObserver in
  /// the app to hang RouteAware on, so this is polled — every 2s, which is
  /// plenty to stop a muted clip shortly after the page is covered.
  final bool Function() isCurrent;
  final Duration length;
  // Header strip is much wider than a thumbnail, so cap it higher.
  final PreviewPlayer player = PreviewPlayer(idle: const Duration(minutes: 10), width: 960);
  Timer? _start;
  Timer? _end;
  Timer? _watch;
  bool _started = false;
  bool _disposed = false;

  /// Bumped by stop/dispose so a schedule still awaiting [allowed] (or a
  /// stopBeforePlay still awaiting the connection count) cannot start or
  /// resurrect a clip after the page has moved on.
  int _generation = 0;

  bool _isLive(int generation) => !_disposed && generation == _generation;

  /// Plays [url] from [at] after [delay] if [allowed] still says yes then.
  /// Only the first call per page does anything.
  void schedule(String url, Duration at, {required Future<bool> Function() allowed,
      Duration delay = const Duration(milliseconds: 2500)}) {
    if (_started || _disposed) return;
    _started = true;
    final generation = _generation;
    _start = Timer(delay, () async {
      if (!_isLive(generation) || !isCurrent()) return;
      final ok = await allowed();
      if (!_isLive(generation) || !ok || !isCurrent()) return;
      _watch = Timer.periodic(const Duration(seconds: 2), (_) {
        if (!_isLive(generation)) {
          _watch?.cancel();
        } else if (!isCurrent()) {
          unawaited(stop());
        }
      });
      _end = Timer(length, () {
        if (_isLive(generation)) unawaited(stop());
      });
      await player.open(url, start: at);
      // Covered/disposed while the player was opening: stop() already
      // queued its close behind that open, so nothing more to do here.
    });
  }

  /// Stops the clip. On a one-connection account, waits a moment after a
  /// running clip so the provider frees the slot before playback starts.
  Future<void> stopBeforePlay(Future<int> maxConnections) async {
    final wasOpen = player.isOpen;
    await stop();
    if (_disposed || !wasOpen) return;
    final connections = await maxConnections;
    if (_disposed) return;
    if (connections < 2) {
      await Future<void>.delayed(const Duration(milliseconds: 800));
    }
  }

  Future<void> stop() async {
    _generation++;
    _start?.cancel();
    _end?.cancel();
    _watch?.cancel();
    await player.close();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _start?.cancel();
    _end?.cancel();
    _watch?.cancel();
    player.dispose();
  }
}

/// Where a preview clip should start: a fifth of the way in, kept between
/// 5 and 20 minutes, or 8 minutes when the length is unknown.
Duration previewStart(int? runtimeMinutes) {
  if (runtimeMinutes == null || runtimeMinutes <= 0) return const Duration(minutes: 8);
  final minutes = (runtimeMinutes * 0.2).clamp(5.0, 20.0);
  final capped = runtimeMinutes > 10 ? minutes.clamp(0.0, runtimeMinutes - 5.0) : 1.0;
  return Duration(seconds: (capped * 60).round());
}

/// A header video that fades in over the artwork once its first frame is up.
class HeaderPreviewVideo extends StatelessWidget {
  final PreviewPlayer preview;
  const HeaderPreviewVideo({super.key, required this.preview});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: preview.ready,
      builder: (context, ready, _) {
        final c = preview.controller;
        return AnimatedOpacity(
          opacity: ready && c != null ? 1 : 0,
          duration: const Duration(milliseconds: 700),
          child: ready && c != null
              ? IgnorePointer(child: Video(controller: c, controls: NoVideoControls, fit: BoxFit.cover, fill: Colors.transparent))
              : const SizedBox.expand(),
        );
      },
    );
  }
}

/// Where the pointer sits along a Material slider, from 0 to 1.
///
/// The track is inset by the overlay radius on each side.
double sliderFraction(double dx, double width, {double inset = 16}) {
  final track = width - inset * 2;
  if (track <= 0) return 0;
  return ((dx - inset) / track).clamp(0.0, 1.0);
}
