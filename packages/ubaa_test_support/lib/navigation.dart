import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

Future<void> _pumpStep(
  WidgetTester tester, {
  required bool settle,
  int frames = 6,
}) async {
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    for (var frame = 0; frame < frames; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }
}

/// 确保目标可见后点击，并等待一次稳定帧。
Future<void> tapVisible(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.ensureVisible(finder);
  await _pumpStep(tester, settle: settle);
  await tester.tap(finder);
  await _pumpStep(tester, settle: settle);
}

Future<void> _returnToRootIfMobile(
  WidgetTester tester, {
  bool settle = true,
}) async {
  while (find.byType(NavigationBar).evaluate().isEmpty &&
      find.byType(NavigationRail).evaluate().isEmpty &&
      find.widgetWithText(ListTile, '首页').evaluate().isEmpty) {
    final back = find.byTooltip('返回').hitTestable();
    if (back.evaluate().isEmpty) break;
    await tester.tap(back.first);
    await _pumpStep(tester, settle: settle);
  }
}

Finder uiDestinationFinder(WidgetTester tester, UiDestination destination) {
  if (find.byType(NavigationBar).evaluate().isNotEmpty) {
    return find.byType(NavigationDestination).at(destination.index);
  }
  final rail = find.byType(NavigationRail);
  return rail.evaluate().isEmpty
      ? find.widgetWithText(ListTile, destination.label).first
      : find
            .descendant(of: rail, matching: find.byTooltip(destination.label))
            .first;
}

Future<void> openFeature(
  WidgetTester tester,
  FeatureId feature, {
  bool settle = true,
}) async {
  await _returnToRootIfMobile(tester, settle: settle);
  final destination = UiDestination.forFeature(feature);
  final destFinder = uiDestinationFinder(tester, destination);
  await tester.ensureVisible(destFinder);
  await tester.tap(destFinder);
  await _pumpStep(tester, settle: settle);
  final landingPage = find.byKey(const PageStorageKey('course-hub-landing'));
  Finder card = find.widgetWithText(Card, feature.title);
  if (destination == UiDestination.study && landingPage.evaluate().isNotEmpty) {
    if ({FeatureId.spoc, FeatureId.judge, FeatureId.signin}.contains(feature)) {
      final sources = find.byKey(const ValueKey('course-hub-open-sources'));
      if (sources.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          sources,
          200,
          scrollable: find
              .descendant(of: landingPage, matching: find.byType(Scrollable))
              .first,
        );
      }
      await tapVisible(tester, sources, settle: settle);
      card = find.byKey(ValueKey('course-hub-source-${feature.name}'));
    } else if ({
      FeatureId.schedule,
      FeatureId.exam,
      FeatureId.grades,
    }.contains(feature)) {
      card = find.byKey(ValueKey('course-hub-quick-${feature.name}'));
    }
  }
  if (card.evaluate().isEmpty) {
    final scrollable = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.byType(Scrollable),
    );
    await tester.drag(scrollable, const Offset(0, 2400));
    await _pumpStep(tester, settle: settle);
    await tester.scrollUntilVisible(card, 200, scrollable: scrollable);
  }
  await tester.ensureVisible(card);
  await _pumpStep(tester, settle: settle);
  await tester.tap(card);
  await _pumpStep(tester, settle: settle, frames: 20);
  final landing = find.byKey(ValueKey(('feature-landing', feature)));
  if (landing.evaluate().isNotEmpty) {
    final title = switch (feature) {
      FeatureId.bykc => '选择课程',
      FeatureId.libbook => '预约座位',
      FeatureId.cgyy => '预约研讨室',
      _ => throw StateError('意外子菜单'),
    };
    await tester.tap(
      find.descendant(of: landing, matching: find.widgetWithText(Card, title)),
    );
    await _pumpStep(tester, settle: settle);
  }
}

/// 列表顶部常驻的搜索框；搜索不再藏在面板中。
final searchField = find.byWidgetPredicate(
  (widget) =>
      widget.key == const ValueKey<String>('feature-search-field') ||
      widget.key == const ValueKey<String>('resource-search-field'),
);

/// 打开当前列表的筛选面板；没有可调条件的页面只有常驻搜索框，调用即失败。
Future<void> openQueryPanel(WidgetTester tester) async {
  if (find.byTooltip('关闭筛选').hitTestable().evaluate().isNotEmpty) return;
  final button = find.byWidgetPredicate(
    (widget) =>
        widget.key == const ValueKey<String>('feature-filter-button') ||
        widget.key == const ValueKey<String>('resource-filter-button'),
  );
  if (button.hitTestable().evaluate().isEmpty) {
    fail('找不到可点击的筛选入口；测试不得直接修改页面内部状态');
  }
  expect(button.hitTestable(), findsOneWidget, reason: '筛选入口必须唯一且可点击');
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> closeQueryPanel(WidgetTester tester) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pumpAndSettle();
  final close = find.byTooltip('关闭筛选').hitTestable();
  if (close.evaluate().isNotEmpty) {
    await tester.tap(close);
    await tester.pumpAndSettle();
    return;
  }
  final sheet = find.byType(BottomSheet);
  if (sheet.evaluate().isNotEmpty) {
    Navigator.of(tester.element(sheet.first)).pop();
    await tester.pumpAndSettle();
  }
}

Future<void> openUtility(WidgetTester tester, String title) async {
  await _returnToRootIfMobile(tester);
  final mobile = find.byType(NavigationBar).evaluate().isNotEmpty;
  if (mobile || title == '我的') {
    final target = mobile
        ? find.byKey(const ValueKey('tab-我的'))
        : find.byType(Image).first;
    await tester.tap(target);
    await tester.pumpAndSettle();
    if (title == '我的') return;
  }
  final scrollTarget = find.byTooltip(title).evaluate().isNotEmpty
      ? find.byTooltip(title)
      : find.text(title);
  // 懒加载列表里目标可能尚未构建；`.last` 在空结果上会直接抛错，滚动时先用原查找。
  await tester.scrollUntilVisible(
    scrollTarget,
    250,
    scrollable: find.byType(Scrollable).last,
  );
  final target = scrollTarget.last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

/// 读取常驻搜索框中的关键字。
String searchText(WidgetTester tester) =>
    tester.widget<TextField>(searchField).controller!.text;
