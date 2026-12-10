import 'dart:async';
import 'dart:convert';
import 'dart:ui';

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
    final rect = _read();
    if (rect != null) {
      await windowManager.setBounds(rect);
      if (db.getKv('window_maximized') == '1') await windowManager.maximize();
    } else {
      await windowManager.maximize();
    }
    windowManager.addListener(this);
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
