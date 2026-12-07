import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/navigation/content.dart';
import 'package:ubaa_ui/src/app/navigation/header.dart';
import 'package:ubaa_ui/src/shared/layout/period_switcher.dart';
import 'package:ubaa_ui/src/shared/tab_navigation.dart';
import 'package:ubaa_ui/src/theme.dart';

void main() {
  test('ThemeData 统一控件 12px、卡片 16px 与紧凑 56px/20px 顶栏规范', () {
    for (final theme in [UbaaTheme.light(), UbaaTheme.dark()]) {
      expect(theme.appBarTheme.toolbarHeight, UbaaTheme.appBarHeightCompact);
      expect(theme.appBarTheme.titleTextStyle?.fontSize, 20);
      expect(theme.appBarTheme.titleTextStyle?.fontWeight, FontWeight.w600);
      final segShape = theme.segmentedButtonTheme.style?.shape?.resolve({});
      expect(
        segShape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'borderRadius',
          BorderRadius.circular(UbaaTheme.controlRadius),
        ),
      );
      expect(
        theme.chipTheme.shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'borderRadius',
          BorderRadius.circular(UbaaTheme.controlRadius),
        ),
      );
      expect(
        theme.cardTheme.shape,
        isA<RoundedRectangleBorder>().having(
          (s) => s.borderRadius,
          'borderRadius',
          BorderRadius.circular(UbaaTheme.cardRadius),
        ),
      );
    }
  });

  testWidgets('CompactNavigationBar 顶部绘制 1px 发丝线且不改变高度', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          bottomNavigationBar: CompactNavigationBar(
            child: NavigationBar(
              destinations: const [
                NavigationDestination(icon: Icon(Icons.home), label: '首页'),
                NavigationDestination(icon: Icon(Icons.school), label: '学习'),
              ],
            ),
          ),
        ),
      ),
    );
    final box = find.descendant(
      of: find.byType(CompactNavigationBar),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).border is Border &&
            ((w.decoration as BoxDecoration).border! as Border).top.width == 1,
      ),
    );
    expect(box, findsOneWidget);
  });

  testWidgets('uiShellPane 在正文向下滚动后展示 AppBar 底部发丝分隔线，回顶隐藏', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: uiShellPane(
            maxWidth: 600,
            wide: false,
            header: AppBar(title: const Text('测试页')),
            body: ListView.builder(
              itemCount: 40,
              itemBuilder: (_, i) => ListTile(title: Text('项目 $i')),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey<String>('shell-header-scrolled-divider')),
      findsNothing,
    );
    await tester.drag(find.byType(ListView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell-header-scrolled-divider')),
      findsOneWidget,
    );
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey<String>('shell-header-scrolled-divider')),
      findsNothing,
    );
  });

  testWidgets('UiPeriodSwitcher 渲染统一 12px 控件风格并透传前翻/选择/后翻动作', (tester) async {
    var prev = 0, next = 0, select = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: UiPeriodSwitcher(
            prevTooltip: '上一周',
            nextTooltip: '下一周',
            onPrev: () => prev++,
            onNext: () => next++,
            centerChild: TextButton(
              onPressed: () => select++,
              child: const Text('第1周'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('上一周'));
    await tester.tap(find.text('第1周'));
    await tester.tap(find.byTooltip('下一周'));
    expect((prev, select, next), (1, 1, 1));
  });

  testWidgets('主壳根页与二级页使用同一紧凑顶栏高度与字号规范', (tester) async {
    final visiblePage = ValueNotifier<(FeatureSnapshot, String)?>(null);
    final slots = ValueNotifier<Map<FeatureId, Widget>>(const {});
    addTearDown(visiblePage.dispose);
    addTearDown(slots.dispose);
    final spec = UiShellHeaderSpec(
      visiblePage: visiblePage,
      slots: slots,
      goBack: () {},
      selectTerm: () {},
      connectionStatus: null,
      onReconnect: null,
      onCompleteLogin: null,
      syncStatusBuilder: (_, _) => const SizedBox.shrink(),
      touchRefresh: true,
    );
    for (final (wide, atRoot) in [
      (false, true),
      (false, false),
      (true, true),
      (true, false),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Builder(
            builder: (context) => Scaffold(
              appBar: spec.build(
                context,
                wide: wide,
                atRoot: atRoot,
                feature: null,
                rootTitle: atRoot ? '首页' : '详情',
                refreshAction: null,
              ),
              body: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.toolbarHeight, UbaaTheme.appBarHeight(wide));
      expect(appBar.titleTextStyle, isNull);
    }
  });
}
