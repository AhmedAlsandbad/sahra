import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import '../core/db.dart';

/// Remembers the desktop window's size and position across launches
/// (stored in the global database). The first launch opens maximised.
class WindowStateKeeper with WindowListener {
  final Db db;

  /// While true (e.g. the player is open, which resizes the window for
  /// picture-in-picture), changes are not saved.
  final bool Function() paused;
  Timer? _save;

  WindowStateKeeper(this.db, {required this.paused});

  static const _key = 'window_bounds';

  /// Restores the saved bounds if they are still on a screen-sized area,
  /// otherwise maximises. Then starts tracking changes.
  Future<void> restore() async {
    var rect = _read();
    if (rect != null) rect = await _onConnectedScreen(rect);
    if (rect != null) {
      await windowManager.setBounds(rect);
      if (db.getKv('window_maximized') == '1') await windowManager.maximize();
    } else {
      await windowManager.maximize();
    }
    windowManager.addListener(this);
  }

  /// [r] when enough of it shows on a connected screen; else the same size
  /// centred on the main screen (a window saved on a display that is now
  /// unplugged would otherwise open out of sight); null when unknown.
  static Future<Rect?> _onConnectedScreen(Rect r) async {
    try {
      final displays = await screenRetriever.getAllDisplays();
      final areas = [
        for (final d in displays) (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size),
      ];
      if (areas.isEmpty) return r;
      final fitted = placeOnScreens(r, areas);
      return fitted;
    } catch (_) {
      return r;
    }
  }

  /// Pure part of [_onConnectedScreen]: keeps [r] if at least a 200×100
  /// patch of it is on one of [screens], else centres it (shrunk to fit)
  /// on the first screen.
  static Rect placeOnScreens(Rect r, List<Rect> screens) {
    for (final s in screens) {
      final o = r.intersect(s);
      if (o.width >= 200 && o.height >= 100) return r;
    }
    final main = screens.first;
    final w = r.width.clamp(600.0, main.width), h = r.height.clamp(400.0, main.height);
    return Rect.fromCenter(center: main.center, width: w.toDouble(), height: h.toDouble());
  }

  Rect? _read() {
    try {
      final raw = db.getKv(_key);
      if (raw == null) return null;
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final r = Rect.fromLTWH((m['x'] as num).toDouble(), (m['y'] as num).toDouble(),
          (m['w'] as num).toDouble(), (m['h'] as num).toDouble());
      // Ignore nonsense (e.g. saved while minimised or on a removed display).
      if (r.width < 600 || r.height < 400 || r.left.abs() > 20000 || r.top.abs() > 20000) return null;
      return r;
    } catch (_) {
      return null;
    }
  }

  void _schedule() {
    _save?.cancel();
    _save = Timer(const Duration(milliseconds: 600), () async {
      try {
        if (paused() || await windowManager.isFullScreen() || await windowManager.isMinimized()) return;
        final maximized = await windowManager.isMaximized();
        db.setKv('window_maximized', maximized ? '1' : '0');
        if (maximized) return;
        final b = await windowManager.getBounds();
        if (b.width < 600 || b.height < 400) return;
        db.setKv(_key, jsonEncode({'x': b.left, 'y': b.top, 'w': b.width, 'h': b.height}));
      } catch (_) {}
    });
  }

  @override
  void onWindowResized() => _schedule();

  @override
  void onWindowMoved() => _schedule();

  @override
  void onWindowMaximize() => _schedule();

  @override
  void onWindowUnmaximize() => _schedule();
}
