import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/shared/layout/page_transition.dart';

void main() {
  testWidgets('进入和返回动画复用静态正文的绘制结果', (tester) async {
    var paints = 0;
    final content = CustomPaint(painter: _PaintCounter(() => paints++));
    Future<void> mount(int page) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiPageTransition(pageKey: page, order: page, child: content),
        ),
      ),
    );
    await mount(0);
    for (final page in [1, 0]) {
      await mount(page);
      await tester.pump(const Duration(milliseconds: 16));
      final before = paints;
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(paints, before, reason: '只有透明度和位置变化时，不重新绘制静态正文');
      await tester.pumpAndSettle();
    }
  });

  testWidgets('切页和切换侧滑能力保留输入状态，减少动态效果时直接显示内容', (tester) async {
    Future<void> mount(int page, bool back, bool reduced) => tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: Scaffold(
            body: UiPageTransition(
              pageKey: page,
              order: page,
              onBack: back ? () {} : null,
              child: const TextField(),
            ),
          ),
        ),
      ),
    );
    await mount(0, false, false);
    await tester.enterText(find.byType(TextField), '保留中的输入');
    await mount(1, true, false);
    await tester.pumpAndSettle();
    expect(find.text('保留中的输入'), findsOneWidget);
    await mount(2, false, true);
    await tester.pump();
    expect(find.text('保留中的输入').hitTestable(), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('顺序变大从右侧滑入、变小从左侧滑入，换序列只淡入', (tester) async {
    Future<void> mount(int order, String lane) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiPageTransition(
            pageKey: (lane, order),
            order: order,
            lane: lane,
            child: const Center(child: Text('正文')),
          ),
        ),
      ),
    );
    await mount(3, '周');
    final rest = tester.getCenter(find.text('正文')).dx;
    Future<double> entering(int order, String lane) async {
      await mount(order, lane);
      await tester.pump(const Duration(milliseconds: 40));
      final dx = tester.getCenter(find.text('正文')).dx - rest;
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text('正文')).dx, rest);
      return dx;
    }

    expect(await entering(4, '周'), greaterThan(0));
    expect(await entering(2, '周'), lessThan(0));
    expect(await entering(9, '月'), 0);
  });

  testWidgets('左缘短拖回弹、超过阈值返回，正文水平拖动不触发返回', (tester) async {
    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiPageTransition(
            pageKey: 1,
            order: 1,
            onBack: () => backs++,
            child: const Center(child: Text('详情正文')),
          ),
        ),
      ),
    );
    final original = tester.getCenter(find.text('详情正文'));
    await tester.timedDragFrom(
      const Offset(4, 200),
      const Offset(70, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(backs, 0);
    expect(tester.getCenter(find.text('详情正文')), original);
    await tester.timedDragFrom(
      const Offset(200, 200),
      const Offset(350, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(backs, 0);
    await tester.timedDragFrom(
      const Offset(4, 200),
      const Offset(350, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(backs, 1);
    expect(tester.getCenter(find.text('详情正文')), original);
  });

  testWidgets('UiPageTransition 使用 FadeTransition 避免全屏 Opacity saveLayer', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: UiPageTransition(pageKey: 1, order: 1, child: Text('内容')),
        ),
      ),
    );
    expect(find.byType(FadeTransition), findsWidgets);
    expect(find.byType(Opacity), findsNothing);
  });

  testWidgets('UiSecondaryRouteLayer 协调进退场并在退出结束后释放二级子树', (tester) async {
    Future<void> mount(Widget? secondary) => tester.pumpWidget(
      MaterialApp(
        home: UiSecondaryRouteLayer(
          root: const Scaffold(body: Center(child: Text('底层页'))),
          secondary: secondary,
          secondaryKey: secondary == null ? null : 'detail',
        ),
      ),
    );

    await mount(null);
    expect(find.text('底层页'), findsOneWidget);
    expect(find.text('二级页'), findsNothing);

    await mount(const Scaffold(body: Center(child: Text('二级页'))));
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getTopLeft(find.text('二级页')).dx, greaterThan(10));
    expect(tester.getCenter(find.text('底层页')).dx, lessThan(400));

    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('二级页')).dx, 400);

    await mount(null);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('二级页'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('二级页'), findsNothing);
    expect(find.text('底层页'), findsOneWidget);
  });

  testWidgets('UiSecondaryRouteLayer 持久二级槽位退场后保留状态并停用展示', (tester) async {
    var persistentActive = true;
    const persistent = Scaffold(body: Center(child: TextField()));
    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: UiSecondaryRouteLayer(
          root: const Scaffold(body: Center(child: Text('底层页'))),
          secondary: null,
          secondaryKey: null,
          persistentSecondary: persistent,
          persistentActive: persistentActive,
        ),
      ),
    );

    await mount();
    await tester.enterText(find.byType(TextField), '保留搜索词');
    persistentActive = false;
    await mount();
    await tester.pumpAndSettle();
    expect(find.text('保留搜索词'), findsNothing);
    expect(find.text('保留搜索词', skipOffstage: false), findsOneWidget);

    persistentActive = true;
    await mount();
    await tester.pumpAndSettle();
    expect(find.text('保留搜索词'), findsOneWidget);
  });

  testWidgets('二级页铺设不透明背景并在静止覆盖时撤除底层黑色遮罩，避免正文透灰', (tester) async {
    const surface = Color(0xFFF8FAFC);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(scaffoldBackgroundColor: surface),
        home: const UiSecondaryRouteLayer(
          root: Text('底层页'),
          secondary: Text('透明二级页正文'),
          secondaryKey: 'k1',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('scrim-layer')),
        matching: find.byType(ColoredBox),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<Object>(('ephemeral', 'k1'))),
        matching: find.byWidgetPredicate(
          (w) => w is Material && w.color == surface,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('二级页内嵌 ListTile 时有独立的 Material 画布，不触发水波纹不可见断言', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiSecondaryRouteLayer(
            root: const Text('底层页'),
            secondary: ListView(
              children: [ListTile(title: const Text('分组'), onTap: () {})],
            ),
            secondaryKey: 'k2',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('分组'));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('UiPageTransition 边缘滑动与回弹期间不触发正文或手势层 setState 重建', (
    tester,
  ) async {
    var childBuilds = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiPageTransition(
            pageKey: 1,
            order: 1,
            onBack: () {},
            child: Builder(
              builder: (_) {
                childBuilds++;
                return const Center(child: Text('滑动正文'));
              },
            ),
          ),
        ),
      ),
    );
    expect(childBuilds, 1);

    final detectorBefore = tester.widget<GestureDetector>(
      find.byType(GestureDetector),
    );
    final gesture = await tester.startGesture(const Offset(4, 200));
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    final detectorDuring = tester.widget<GestureDetector>(
      find.byType(GestureDetector),
    );
    expect(
      identical(detectorDuring, detectorBefore),
      isTrue,
      reason: '边缘拖动期间不应触发 UiPageTransition setState 重建手势层',
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 50));
    final detectorSettling = tester.widget<GestureDetector>(
      find.byType(GestureDetector),
    );
    expect(
      identical(detectorSettling, detectorBefore),
      isTrue,
      reason: '回弹动画期间不应触发 UiPageTransition setState 重建手势层',
    );
    await tester.pumpAndSettle();

    expect(childBuilds, 1, reason: '边缘拖动和回弹动画期间不应重建子树');
  });
}

class _PaintCounter extends CustomPainter {
  _PaintCounter(this.onPaint);
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.blue);
  }

  @override
  bool shouldRepaint(covariant _PaintCounter oldDelegate) => false;
}
