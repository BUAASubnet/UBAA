import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/shared/layout/page_transition.dart';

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

  testWidgets('UiSecondaryRouteLayer 三层叠加时 L1 保留并视差，L2 在上方且退场平滑回到 L1', (
    tester,
  ) async {
    Widget? secondary;
    Object? secondaryKey;
    Widget? persistent;
    var persistentActive = false;
    var backs = 0;
    final canBack = ValueNotifier<bool>(true);
    addTearDown(canBack.dispose);

    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: UiSecondaryRouteLayer(
          root: const Scaffold(body: Center(child: Text('底层页'))),
          secondary: secondary,
          secondaryKey: secondaryKey,
          persistentSecondary: persistent,
          persistentActive: persistentActive,
          canBackListenable: canBack,
          canBack: () => canBack.value,
          onBack: () => backs++,
        ),
      ),
    );

    await mount();
    expect(find.text('底层页'), findsOneWidget);

    // L0 -> L1
    secondary = Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: const [Text('一级页'), TextField()],
        ),
      ),
    );
    secondaryKey = 'l1';
    await mount();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '一级输入');

    // L1 -> L2
    persistent = const Scaffold(body: Center(child: Text('二级页')));
    persistentActive = true;
    await mount();
    await tester.pump(const Duration(milliseconds: 80));

    // L2 滑入期间：L1 保留并向左视差，L0 已 Offstage，L2 位于 L1 上方，次级遮罩出现。
    expect(find.text('一级页'), findsOneWidget);
    expect(tester.getCenter(find.text('一级页')).dx, lessThan(400));
    expect(tester.getTopLeft(find.text('二级页')).dx, greaterThan(10));
    expect(find.text('底层页'), findsNothing);
    expect(find.text('底层页', skipOffstage: false), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('secondary-scrim-layer')),
        matching: find.byType(ColoredBox),
      ),
      findsOneWidget,
    );
    final stack = tester.widget<Stack>(find.byType(Stack).first);
    final l1Index = stack.children.indexWhere(
      (c) => c.key == const ValueKey<Object>(('ephemeral', 'l1')),
    );
    final l2Index = stack.children.indexWhere(
      (c) => c.key == const ValueKey<String>('persistent-secondary-layer'),
    );
    expect(l1Index, greaterThanOrEqualTo(0));
    expect(l2Index, greaterThan(l1Index), reason: 'L2 必须绘制在 L1 上方');

    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('二级页')).dx, 400);
    expect(find.text('一级输入'), findsNothing);
    expect(find.text('一级输入', skipOffstage: false), findsOneWidget);

    // canBackListenable 动态开关 edge-back-layer
    expect(
      find.byKey(const ValueKey<String>('edge-back-layer')),
      findsOneWidget,
    );
    canBack.value = false;
    await tester.pump();
    expect(find.byKey(const ValueKey<String>('edge-back-layer')), findsNothing);
    canBack.value = true;
    await tester.pump();
    expect(
      find.byKey(const ValueKey<String>('edge-back-layer')),
      findsOneWidget,
    );

    // L2 -> L1 左缘侧滑
    final drag = await tester.startGesture(const Offset(4, 200));
    await drag.moveBy(const Offset(320, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('二级页')).dx, greaterThan(200));
    expect(find.text('一级页'), findsOneWidget);
    expect(find.text('底层页'), findsNothing);
    await drag.up();
    await tester.pump();
    expect(backs, 1);

    // 响应 onBack：L2 向右滑出，L1 从左侧归位（不得从右侧滑入）
    persistentActive = false;
    await mount();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getTopLeft(find.text('二级页')).dx, greaterThan(200));
    expect(tester.getCenter(find.text('一级页')).dx, lessThanOrEqualTo(400));

    await tester.pumpAndSettle();
    expect(find.text('一级输入'), findsOneWidget);
    expect(find.text('二级页'), findsNothing);
    expect(find.text('二级页', skipOffstage: false), findsOneWidget);

    // L1 -> L2 -> 新 L1（如从功能页直接跳转新课程页）
    persistentActive = true;
    await mount();
    await tester.pumpAndSettle();
    persistentActive = false;
    secondary = const Scaffold(body: Center(child: Text('新一级页')));
    secondaryKey = 'l1-next';
    await mount();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('新一级页'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('新一级页'), findsOneWidget);

    // L1 + L2 -> L0 同时退场
    persistentActive = true;
    await mount();
    await tester.pumpAndSettle();
    persistentActive = false;
    secondary = null;
    secondaryKey = null;
    await mount();
    await tester.pumpAndSettle();
    expect(find.text('底层页'), findsOneWidget);
    expect(find.text('新一级页'), findsNothing);
    expect(find.text('二级页'), findsNothing);
  });

  testWidgets('UiPageTransition active 从 false 切回 true 时不播放反向滑入', (
    tester,
  ) async {
    Future<void> mount(int page, bool active) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiPageTransition(
            pageKey: page,
            order: page,
            active: active,
            child: const Center(child: Text('内容')),
          ),
        ),
      ),
    );

    await mount(2, true);
    final rest = tester.getCenter(find.text('内容')).dx;
    await mount(2, false);
    await mount(1, true);
    await tester.pump(const Duration(milliseconds: 40));
    expect(tester.getCenter(find.text('内容')).dx, rest);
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
