import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/features/bhpan/create_menu.dart';

void main() {
  testWidgets('BhpanCreateMenu 不在 build 中重建 CurvedAnimation 且正确释放', (
    tester,
  ) async {
    Widget buildMenu({VoidCallback? onUpload}) => MaterialApp(
      home: Scaffold(
        body: BhpanCreateMenu(
          enabled: true,
          onUpload: onUpload ?? () {},
          onNewFolder: () {},
        ),
      ),
    );

    await tester.pumpWidget(buildMenu());
    await tester.tap(find.byKey(const ValueKey('bhpan-create')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final menu = find.byType(BhpanCreateMenu);
    final fadeFinder = find.descendant(
      of: menu,
      matching: find.byType(FadeTransition),
    );
    final slideFinder = find.descendant(
      of: menu,
      matching: find.byType(SlideTransition),
    );
    final firstOpacity = tester.widget<FadeTransition>(fadeFinder).opacity;
    final firstSlide = tester.widget<SlideTransition>(slideFinder).position;

    // 动画推进与父组件更新后，沿用同一 CurvedAnimation 与动画实例。
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpWidget(buildMenu(onUpload: () {}));
    await tester.pump();

    final secondOpacity = tester.widget<FadeTransition>(fadeFinder).opacity;
    final secondSlide = tester.widget<SlideTransition>(slideFinder).position;

    expect(identical(firstOpacity, secondOpacity), isTrue);
    expect(identical(firstSlide, secondSlide), isTrue);

    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
