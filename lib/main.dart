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
import 'state/updates.dart';
import 'state/window_state.dart';
import 'ui/widgets/update_dialog.dart';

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
    // First frame immediately: a slow Keychain read or DB migration used to
    // mean no window at all until every startup await finished. _Boot shows
    // a splash while init runs behind it, then swaps in the real app.
    runApp(const _Boot());
  }, (error, stack) {
    debugPrint('Zone error: $error');
  });
}

bool get _isDesktop => Platform.isWindows || Platform.isMacOS;

/// Splash shell that runs startup init behind the first frame.
class _Boot extends StatefulWidget {
  const _Boot();

  @override
  State<_Boot> createState() => _BootState();
}

class _BootState extends State<_Boot> {
  bool _ready = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Notifications are only needed for new-episode alerts, well after
    // startup; set them up after the splash's first frame instead of
    // gating the window on them.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDesktop) unawaited(_setupNotifier());
    });
    unawaited(_start());
  }

  Future<void> _setupNotifier() async {
    try {
      await localNotifier.setup(appName: 'Sahra', shortcutPolicy: ShortcutPolicy.requireCreate);
    } catch (_) {}
  }

  Future<void> _initWindow() async {
    try {
      await windowManager.ensureInitialized();
      // 720x480 (was 900x600): compact layout + split-screen reachable (HIG).
      await windowManager.setMinimumSize(const Size(720, 480));
      await windowManager.setTitle('Sahra');
    } catch (_) {}
  }

  Future<void> _start() async {
    try {
      // Window setup and app init (DB open/migration, Keychain read) are
      // independent; run them together instead of back to back.
      await Future.wait([
        if (_isDesktop) _initWindow(),
        AppState.instance.init(),
      ]);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
      return;
    }
    if (_isDesktop) {
      // Reopen at the last size and position (first launch: maximised).
      try {
        final app = AppState.instance;
        await WindowStateKeeper(app.accounts.global, paused: () => app.isPlaying).restore();
      } catch (_) {}
      // macOS: dark title bar in the app's background colour (no grey strip).
      await MacBridge.applyWindowChrome(kBg);
    }
    if (mounted) setState(() => _ready = true);
    if (_isDesktop) unawaited(_offerUpdate());
  }

  /// A newer build found at launch is offered once nothing is playing.
  Future<void> _offerUpdate() async {
    try {
      final newer = await Updates.instance.checkOnLaunch();
      final ctx = AppState.instance.navigatorKey.currentContext;
      if (newer != null && ctx != null && ctx.mounted) await showUpdateDialog(ctx, newer);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    if (error != null) return _StartupError(error);
    if (_ready) return SahraApp();
    return const _Splash();
  }
}

/// Brand mark + spinner on the app background; no text, so it reads the
/// same before the saved language/theme are loaded.
class _Splash extends StatelessWidget {
  const _Splash();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: Scaffold(
        backgroundColor: kBg,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(20)),
                clipBehavior: Clip.antiAlias,
                child: Image.asset('assets/sahra_brand.png', fit: BoxFit.cover, cacheWidth: 216),
              ),
              const SizedBox(height: 24),
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: kAccent),
              ),
            ],
          ),
        ),
      ),
    );
  }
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
