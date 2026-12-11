import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// A small, muted second player for seek thumbnails and channel previews.
///
/// It opens lazily on first use and closes itself after [idle] without
/// activity, so it holds a provider connection only while it is on screen.
class PreviewPlayer {
  PreviewPlayer({this.idle = const Duration(seconds: 12)});

  final Duration idle;
  Player? _player;
  VideoController? _controller;
  String? _url;
  Timer? _idleTimer;
  Timer? _seekDebounce;
  Future<void>? _opening;
  final ValueNotifier<bool> ready = ValueNotifier(false);

  VideoController? get controller => _controller;
  bool get isOpen => _player != null;

  /// Opens [url] muted. Live streams play; VOD stays paused for seeking.
  Future<void> open(String url, {bool live = false}) async {
    _touch();
    if (_url == url && _player != null) return _opening ?? Future.value();
    await close();
    final p = Player(configuration: PlayerConfiguration(bufferSize: 8 * 1024 * 1024));
    _player = p;
    _controller = VideoController(p);
    _url = url;
    ready.value = false;
    final op = () async {
      try {
        await p.setVolume(0);
      } catch (_) {}
      try {
        final dynamic native = p.platform;
        for (final e in <String, String>{
          'aid': 'no',
          'sid': 'no',
          'hr-seek': 'no',
          'cache-secs': live ? '4' : '2',
          'demuxer-max-bytes': '8MiB',
          'demuxer-max-back-bytes': '2MiB',
          'demuxer-readahead-secs': '2',
          'scale': 'bilinear',
          'dscale': 'bilinear',
        }.entries) {
          try {
            await native.setProperty(e.key, e.value);
          } catch (_) {}
        }
      } catch (_) {}
      if (_player != p) return;
      await p.open(Media(url), play: live);
      if (_player != p) return;
      ready.value = true;
    }();
    _opening = op;
    try {
      await op;
    } catch (_) {
      if (_player == p) await close();
    } finally {
      if (_opening == op) _opening = null;
    }
  }

  /// Seeks the paused preview, debounced so dragging doesn't flood the server.
  void seek(Duration at) {
    _touch();
    _seekDebounce?.cancel();
    _seekDebounce = Timer(const Duration(milliseconds: 140), () async {
      final p = _player;
      if (p == null) return;
      try {
        await _opening;
        if (_player == p) await p.seek(at);
      } catch (_) {}
    });
  }

  void _touch() {
    _idleTimer?.cancel();
    _idleTimer = Timer(idle, () => unawaited(close()));
  }

  Future<void> close() async {
    _idleTimer?.cancel();
    _seekDebounce?.cancel();
    final p = _player;
    _player = null;
    _controller = null;
    _url = null;
    ready.value = false;
    if (p != null) {
      try {
        await p.dispose();
      } catch (_) {}
    }
  }

  void dispose() {
    unawaited(close());
    ready.dispose();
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

/// Where the pointer sits along a Material slider, from 0 to 1.
///
/// The track is inset by the overlay radius on each side.
double sliderFraction(double dx, double width, {double inset = 16}) {
  final track = width - inset * 2;
  if (track <= 0) return 0;
  return ((dx - inset) / track).clamp(0.0, 1.0);
}
