import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'package:local_notifier/local_notifier.dart';
import 'dart:io' show Platform;

import 'app.dart';
import 'core/theme.dart';
import 'platform/mac_bridge.dart';
import 'state/app_state.dart';
import 'state/window_state.dart';

Future<void> main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();

    // Never let a single failing widget or async error take the app down.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      debugPrint('Flutter error: ${details.exceptionAsString()}');
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      debugPrint('Uncaught: $error');
      return true;
    };
    ErrorWidget.builder = (details) => const _SoftError();

    MediaKit.ensureInitialized();
    // Keep more decoded posters in memory so going back never re-decodes.
    // Posters decode at display size, so this ceiling is still generous.
    PaintingBinding.instance.imageCache
      ..maximumSize = Platform.isAndroid ? 400 : 900
      ..maximumSizeBytes = (Platform.isAndroid ? 80 : 200) << 20;
    if (Platform.isWindows || Platform.isMacOS) {
      try {
        await windowManager.ensureInitialized();
        await windowManager.setMinimumSize(const Size(900, 600));
        await windowManager.setTitle('Sahra');
      } catch (_) {}
      try {
        await localNotifier.setup(appName: 'Sahra', shortcutPolicy: ShortcutPolicy.requireCreate);
      } catch (_) {}
    }
    try {
      await AppState.instance.init();
    } catch (e) {
      runApp(_StartupError('$e'));
      return;
    }
    if (Platform.isWindows || Platform.isMacOS) {
      // Reopen at the last size and position (first launch: maximised).
      try {
        final app = AppState.instance;
        await WindowStateKeeper(app.accounts.global, paused: () => app.isPlaying).restore();
      } catch (_) {}
      // macOS: dark title bar in the app's background colour (no grey strip).
      await MacBridge.applyWindowChrome(kBg);
    }
    runApp(SahraApp());
  }, (error, stack) {
    debugPrint('Zone error: $error');
  });
}

/// Replaces the red error screen with a quiet placeholder in release.
class _SoftError extends StatelessWidget {
  const _SoftError();

  @override
  Widget build(BuildContext context) {
    if (kDebugMode) return ColoredBox(color: Color(0x33FF0000));
    return ColoredBox(color: kSurface);
  }
}

class _StartupError extends StatelessWidget {
  final String message;
  const _StartupError(this.message);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline_rounded, size: 48, color: kAccent),
                SizedBox(height: 16),
                Text('Sahra could not start',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                SizedBox(height: 8),
                SelectableText(message,
                    textAlign: TextAlign.center, style: TextStyle(color: kMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
