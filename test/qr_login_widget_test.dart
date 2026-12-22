// Separate from qr_pairing_test.dart: testWidgets initializes
// TestWidgetsFlutterBinding, which mocks HttpClient for the whole
// suite and would break the real loopback server tests there.
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/core/theme.dart';
import 'package:sahra/data/accounts.dart';
import 'package:sahra/ui/screens/login.dart';

void main() {
  testWidgets('login offers Add by QR except when editing', (t) async {
    Widget wrap(Widget child, String lang) => MaterialApp(
          theme: buildTheme(),
          locale: Locale(lang),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: child,
        );

    await t.pumpWidget(wrap(LoginScreen(), 'en'));
    await t.pump();
    expect(find.text('Add by QR from your phone'), findsOneWidget);

    await t.pumpWidget(wrap(LoginScreen(addMode: true), 'en'));
    await t.pump();
    expect(find.text('Add by QR from your phone'), findsOneWidget);

    await t.pumpWidget(wrap(LoginScreen(), 'ar'));
    await t.pump();
    expect(find.text('الإضافة برمز QR من الموبايل'), findsOneWidget);

    await t.pumpWidget(wrap(
        LoginScreen(
            edit: const AccountInfo(
                id: '1', name: 'Home', server: 'http://h', username: 'u')),
        'en'));
    await t.pump();
    expect(find.text('Add by QR from your phone'), findsNothing);
    expect(find.byIcon(Icons.qr_code_2_rounded), findsNothing);
  });

  testWidgets('QR button is visible without scrolling in a small window', (t) async {
    t.view.physicalSize = const Size(900, 620);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      locale: const Locale('en'),
      supportedLocales: const [Locale('ar'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: LoginScreen(addMode: true),
    ));
    await t.pump();
    final rect = t.getRect(find.byKey(const Key('qr-login-button')));
    expect(rect.top, greaterThanOrEqualTo(0));
    expect(rect.bottom, lessThanOrEqualTo(620),
        reason: 'QR button must not sit below the fold: $rect');
  });
}
