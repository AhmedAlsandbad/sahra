import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'app.dart';
import 'core/theme.dart';
import 'state/app_state.dart';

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
    try {
      await AppState.instance.init();
    } catch (e) {
      runApp(_StartupError('$e'));
      return;
    }
    runApp(const SahraApp());
  }, (error, stack) {
    debugPrint('Zone error: $error');
  });
}

/// Replaces the red error screen with a quiet placeholder in release.
class _SoftError extends StatelessWidget {
  const _SoftError();

  @override
  Widget build(BuildContext context) {
    if (kDebugMode) return const ColoredBox(color: Color(0x33FF0000));
    return const ColoredBox(color: kSurface);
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
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded, size: 48, color: kAccent),
                const SizedBox(height: 16),
                const Text('Sahra could not start',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                SelectableText(message,
                    textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
