import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/inspection/backend.dart';
import 'ux_invariants.dart';

Future<void> _pumpViewport(
  WidgetTester tester,
  Widget app, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(app);
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _tapTab(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).hitTestable().last);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openAndReturn(
  WidgetTester tester,
  String label, {
  required FutureOr<void> Function(String screen) check,
  bool settleAfterReturn = true,
}) async {
  final allMatches = find.text(label);
  expect(allMatches, findsWidgets, reason: '应找到入口「$label」');
  await tester.ensureVisible(allMatches.first);
  await tester.pump(const Duration(milliseconds: 150));
  final visible = find.text(label).hitTestable();
  expect(visible, findsWidgets, reason: '滚动后入口「$label」应可点击');
  await tester.tap(visible.first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  await check(label);
  final back = find.byIcon(Icons.arrow_back).hitTestable();
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }
  if (settleAfterReturn) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _checkNetworkRetry(WidgetTester tester, FeatureId feature) async {
  final screen = feature.title;
  final title = find.text('$screen：网络不可用').hitTestable();
  final retry = find.widgetWithText(FilledButton, '重试').hitTestable();
  expect(title, findsOneWidget, reason: '$screen 应显示网络错误');
  expect(retry, findsOneWidget, reason: '$screen 应提供重试操作');
  expect(tester.widget<FilledButton>(retry).onPressed, isNotNull);
  expectCleanSettledExperience(tester, screen: '$screen 网络失败');
  await tester.tap(retry);
  await tester.pumpAndSettle();
  expect(title, findsOneWidget, reason: '$screen 重试仍失败时应保留错误提示');
  expectCleanSettledExperience(tester, screen: '$screen 重试后');
}

void main() {
  testWidgets('待办首轮与清缓存重刷显示骨架，全源失败可重试', (tester) async {
    var gate = Completer<void>();
    var reads = 0;
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    await _pumpViewport(
      tester,
      createInspectionApp(
        state: 'empty',
        beforeRead: () {
          reads++;
          return gate.future;
        },
      ),
    );
    final skeleton = find.byKey(const ValueKey('home-todos-skeleton'));
    final empty = find.text('当前没有待办');
    expect(skeleton, findsOneWidget);
    expect(empty, findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(empty, findsOneWidget);

    gate = Completer<void>();
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final beforeClear = reads;
    await shell.cache.onClearBusinessCache!(shell.cache.cacheAccountId!);
    await tester.pump();
    expect(reads, greaterThan(beforeClear));
    expect(skeleton, findsOneWidget);
    expect(empty, findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(empty, findsOneWidget);

    reads = 0;
    await tester.pumpWidget(const SizedBox());
    await _pumpViewport(
      tester,
      createInspectionApp(
        failingReads: FeatureId.values.toSet(),
        beforeRead: () async {
          reads++;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(empty, findsNothing);
    final failed = find.byKey(const ValueKey('home-todos-failed'));
    expect(failed, findsOneWidget);
    final retry = find.descendant(of: failed, matching: find.text('重试'));
    await tester.ensureVisible(retry);
    final beforeRetry = reads;
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(reads, greaterThan(beforeRetry));
    expect(failed, findsOneWidget);
  });

  testWidgets('全应用体验不变量（手机竖屏）：首屏慢网加载全页面单转圈、顶对齐无居中、无双重缩进', (tester) async {
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    await _pumpViewport(
      tester,
      createInspectionApp(beforeRead: () => gate.future),
    );
    await tester.pump(const Duration(milliseconds: 350));
    expectSingleActiveLoader(tester, screen: '首页首屏加载');
    expectNoBodyCenteredSpinner(tester, screen: '首页首屏加载');
    expectNoFrameworkException(tester, screen: '首页首屏加载');
    expectNoRawErrorLeak(tester, screen: '首页首屏加载');

    // 首页快捷功能（处于挂起慢网加载态）：逐个验证单转圈 + 顶对齐几何坐标！
    for (final feature in const <String>['课表', '博雅课程', '空教室', '成绩']) {
      await _openAndReturn(
        tester,
        feature,
        settleAfterReturn: false,
        check: (name) {
          expectSingleActiveLoader(
            tester,
            screen: '首屏慢网-$name',
            requireOne: true,
          );
          expectNoBodyCenteredSpinner(tester, screen: '首屏慢网-$name');
          expectNoFrameworkException(tester, screen: '首屏慢网-$name');
          expectNoRawErrorLeak(tester, screen: '首屏慢网-$name');
          if (visibleActiveLoaders(tester)
              .any((l) => !l.inHeader && l.widget is LinearProgressIndicator)) {
            expectTopAlignedLoaderGeometry(tester, screen: '首屏慢网-$name');
          }
        },
      );
    }

    gate.complete();
    await tester.pumpAndSettle();
    expectCleanSettledExperience(tester, screen: '首页稳态');
  });

  testWidgets('全应用体验不变量（手机竖屏）：全部主导航 + 学习/校园全部功能页 + 健康云巡检', (tester) async {
    await _pumpViewport(tester, createInspectionApp(state: 'normal'));
    await tester.pumpAndSettle();
    expectCleanSettledExperience(tester, screen: '首页');

    // 1. 首页直达功能页
    for (final feature in const <String>['课表', '博雅课程', '空教室', '成绩']) {
      await _openAndReturn(
        tester,
        feature,
        check: (name) => expectCleanSettledExperience(tester, screen: name),
      );
    }

    // 2. 学习 tab
    await _tapTab(tester, '学习');
    expectCleanSettledExperience(tester, screen: '学习中心');

    // 3. 日程 tab（列表/周/月切换）
    await _tapTab(tester, '日程');
    expectCleanSettledExperience(tester, screen: '日程-列表');
    for (final mode in const <String>['周', '月', '列表']) {
      final tab = find.text(mode).hitTestable();
      if (tab.evaluate().isNotEmpty) {
        await tester.tap(tab.first);
        await tester.pump(const Duration(milliseconds: 250));
        expectCleanSettledExperience(tester, screen: '日程-$mode');
      }
    }

    // 4. 校园 tab 全入口遍历（覆盖全部校园服务与独立工具页，禁止静默跳过）
    await _tapTab(tester, '校园');
    expectCleanSettledExperience(tester, screen: '校园服务');
    for (final item in const <String>[
      'iHome',
      '云盘',
      '财务查询',
      '空教室查询',
      '图书馆座位',
      '研讨室预约',
      '阳光打卡',
      '健康云',
    ]) {
      final target = find.text(item);
      if (target.hitTestable().evaluate().isEmpty) {
        final scrollable = find.byType(Scrollable).hitTestable();
        if (scrollable.evaluate().isNotEmpty) {
          await tester.scrollUntilVisible(
            target,
            180,
            scrollable: scrollable.first,
          );
        }
      }
      expect(target, findsAtLeastNWidgets(1), reason: '校园页缺少预期入口：$item');
      await _openAndReturn(
        tester,
        item,
        check: (name) => expectCleanSettledExperience(tester, screen: name),
      );
    }

    // 5. 我的 + 设置
    await _tapTab(tester, '我的');
    expectCleanSettledExperience(tester, screen: '我的');
    await _openAndReturn(
      tester,
      '设置',
      check: (name) => expectCleanSettledExperience(tester, screen: name),
    );
  });

  testWidgets('全应用体验不变量（宽屏桌面 1024x768 + 网络失败态）：零溢出、零内部堆栈泄露、可重试', (
    tester,
  ) async {
    await _pumpViewport(
      tester,
      createInspectionApp(
        state: 'normal',
        failingReads: const <FeatureId>{
          FeatureId.exam,
          FeatureId.grades,
          FeatureId.bykc,
          FeatureId.cgyy,
        },
      ),
      size: const Size(1024, 768),
    );
    await tester.pumpAndSettle();
    expectCleanSettledExperience(tester, screen: '宽屏首页-部分失败态');

    for (final (label, feature) in const [
      ('博雅课程', FeatureId.bykc),
      ('成绩', FeatureId.grades),
    ]) {
      await _openAndReturn(
        tester,
        label,
        check: (_) => _checkNetworkRetry(tester, feature),
      );
    }
    await _tapTab(tester, '学习');
    await _openAndReturn(
      tester,
      '考试',
      check: (_) => _checkNetworkRetry(tester, FeatureId.exam),
    );
    await _tapTab(tester, '校园');
    await _openAndReturn(
      tester,
      '研讨室预约',
      check: (_) => _checkNetworkRetry(tester, FeatureId.cgyy),
    );

    for (final tab in const <String>['学习', '日程', '校园', '我的', '设置']) {
      final target = find.text(tab).hitTestable();
      if (target.evaluate().isEmpty) continue;
      await tester.tap(target.first);
      await tester.pump(const Duration(milliseconds: 300));
      expectCleanSettledExperience(tester, screen: '宽屏-$tab');
    }
  });

  testWidgets('全应用体验不变量（空数据态）：全部页面展示清晰空态而非崩溃或大块异常空白', (tester) async {
    await _pumpViewport(tester, createInspectionApp(state: 'empty'));
    await tester.pumpAndSettle();
    expectCleanSettledExperience(tester, screen: '空数据-首页');

    for (final (feature, emptyTitle) in const [
      ('博雅课程', '暂无博雅课程数据'),
      ('成绩', '暂无成绩查询数据'),
      ('空教室', '暂无空教室查询数据'),
    ]) {
      await _openAndReturn(
        tester,
        feature,
        check: (screen) {
          expect(find.text(emptyTitle).hitTestable(), findsOneWidget);
          expectCleanSettledExperience(tester, screen: '空数据-$screen');
        },
      );
    }

    for (final tab in const <String>['学习', '日程', '校园', '我的']) {
      await _tapTab(tester, tab);
      expectCleanSettledExperience(tester, screen: '空数据-$tab');
    }
  });
}
