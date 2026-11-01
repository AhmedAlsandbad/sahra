import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/ui/widgets/folder_tile.dart';
import 'package:sahra/ui/screens/details_common.dart';

void main() {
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
              meta: const ['2026', 'دراما', 'الموسم الأول'],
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

}
