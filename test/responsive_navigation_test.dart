import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sahra/ui/widgets/folder_tile.dart';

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
}
