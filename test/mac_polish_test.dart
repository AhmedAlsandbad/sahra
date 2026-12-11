import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/app_version.dart';
import 'package:sahra/data/xtream_api.dart';
import 'package:sahra/platform/mac_bridge.dart';
import 'package:sahra/ui/widgets/mac_title_bar.dart';
import 'package:sahra/ui/widgets/stream_preview.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('version label', () {
    test('matches pubspec version', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final line = RegExp(r'^version:\s*(\S+)', multiLine: true).firstMatch(pubspec)!.group(1)!;
      expect(line.split('+').first, kAppVersion);
    });

    test('shows the CI build number, or says local build', () {
      expect(appVersionLabel(ar: false, version: '0.8.0', build: '32'), 'Version 0.8.0 (build 32)');
      expect(appVersionLabel(ar: false, version: '0.8.0', build: ''), 'Version 0.8.0 (local build)');
      expect(appVersionLabel(ar: true, version: '0.8.0', build: '32'), contains('32'));
    });
  });

  test('max connections from Xtream user_info', () {
    expect(parseMaxConnections({'max_connections': '2'}), 2);
    expect(parseMaxConnections({'max_connections': 3}), 3);
    expect(parseMaxConnections({'max_connections': ''}), 1);
    expect(parseMaxConnections({'max_connections': '0'}), 1);
    expect(parseMaxConnections({}), 1);
  });

  test('slider fraction skips the overlay inset and clamps', () {
    expect(sliderFraction(16, 216), 0);
    expect(sliderFraction(116, 216), closeTo(0.5, 1e-9));
    expect(sliderFraction(500, 216), 1);
    expect(sliderFraction(-5, 216), 0);
    expect(sliderFraction(10, 20), 0);
  });

  group('mac title bar', () {
    setUp(() {
      MacBridge.debugReset();
      MacBridge.debugSupported = true;
    });
    tearDown(MacBridge.debugReset);

    test('inset is the title bar height, and 0 in full screen or when hidden', () {
      MacBridge.debugSetTitleBar(height: 28);
      expect(MacBridge.titleBarInset.value, 28);
      MacBridge.debugSetTitleBar(height: 28, fullScreen: true);
      expect(MacBridge.titleBarInset.value, 0);
      MacBridge.debugSetTitleBar(height: 28);
      MacBridge.setTitleBarHidden(true);
      expect(MacBridge.titleBarInset.value, 0);
      MacBridge.setTitleBarHidden(false);
      expect(MacBridge.titleBarInset.value, 28);
    });

    testWidgets('frame pads the top by the inset', (tester) async {
      MacBridge.debugSetTitleBar(height: 28);
      double? top;
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MacTitleBarFrame(child: child!),
        home: Builder(builder: (context) {
          top = MediaQuery.paddingOf(context).top;
          return const SizedBox();
        }),
      ));
      expect(top, 28);

      MacBridge.debugSetTitleBar(height: 28, fullScreen: true);
      await tester.pump();
      expect(top, 0);
    });

    testWidgets('frame does nothing off macOS', (tester) async {
      MacBridge.debugSupported = false;
      MacBridge.titleBarInset.value = 28;
      double? top;
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MacTitleBarFrame(child: child!),
        home: Builder(builder: (context) {
          top = MediaQuery.paddingOf(context).top;
          return const SizedBox();
        }),
      ));
      expect(top, 0);
    });
  });
}
