import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/ui/widgets/folder_tile.dart';
import 'package:sahra/ui/widgets/cards.dart';
import 'package:sahra/ui/screens/details_common.dart';
import 'package:sahra/ui/widgets/ui_kit.dart';

void main() {
  testWidgets('returning from details restores the opened card focus', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(builder: (context) {
          return Center(
            child: Hoverable(
              radius: BorderRadius.circular(12),
              onTap: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Details')),
                ),
              ),
              child: const Padding(
                padding: EdgeInsets.all(20),
                child: Text('Open title'),
              ),
            ),
          );
        }),
      ),
    ));
    final card = tester.widget<InkWell>(find.byType(InkWell)).focusNode!;
    await tester.tap(find.text('Open title'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Details'))).pop();
    await tester.pumpAndSettle();
    expect(card.hasPrimaryFocus, isTrue);
  });

  testWidgets('folder drawer and long labels fit a narrow RTL screen', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: FolderDrawerLayout(
            open: true,
            onClose: () {},
            panel: const SidePanel(child: Text('التصنيفات')),
            child: FolderButton(
              label: 'تصنيف طويل جدا للأفلام والمسلسلات والقنوات المفضلة',
              onTap: () {},
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(SidePanel)).width, lessThan(320));
  });
  testWidgets('detail header fits actions on a small RTL display', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SingleChildScrollView(
            child: DetailHeader(
              title: 'اسم مسلسل طويل يعرض على شاشة صغيرة',
              meta: [MetaItem.text('2026'), MetaItem.text('دراما'), MetaItem.badge('HD')],
              plot: 'وصف الحلقة والمسلسل ومعلومات عن العمل الفني.',
              actions: [
                PlayButton(label: 'استمرار الموسم الأول الحلقة التاسعة', onPressed: () {}, progress: 0.5),
                SecondaryButton(icon: Icons.replay, label: 'ابدأ من الأول', onPressed: () {}),
                SecondaryButton(icon: Icons.add, label: 'أضف إلى قائمتي', onPressed: () {}),
              ],
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(PlayButton), findsOneWidget);
  });


  testWidgets('closed folder drawer is inert: no tap, semantics or focus',
      (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    Widget app(bool open) => MaterialApp(
          home: Scaffold(
            body: FolderDrawerLayout(
              open: open,
              onClose: () {},
              panel: SidePanel(
                child: TextButton(
                  onPressed: () => taps++,
                  child: const Text('Drawer action'),
                ),
              ),
              child: const Center(child: Text('Grid')),
            ),
          ),
        );

    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    // Not in the semantics tree while closed.
    expect(find.bySemanticsLabel('Drawer action'), findsNothing);
    // Tab cannot reach it.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.context?.widget,
        isNot(isA<TextButton>()));
    // And it cannot be tapped where it sits off-screen.
    await tester.tapAt(const Offset(20, 300));
    await tester.pump();
    expect(taps, 0);

    // Open: reachable again.
    await tester.pumpWidget(app(true));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Drawer action'), findsOneWidget);
    await tester.tap(find.text('Drawer action'));
    await tester.pump();
    expect(taps, 1);
    semantics.dispose();
  });
}
