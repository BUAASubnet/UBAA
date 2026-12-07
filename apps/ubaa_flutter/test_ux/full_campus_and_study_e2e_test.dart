import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../test/ux/ux_invariants.dart';
import 'support/real_stack_app.dart';

Future<void> _loginReal(WidgetTester tester, RealStackTestEnv stack) async {
  await pumpUntilReal(
    tester,
    () => find.byType(TextField).evaluate().length >= 2,
    reason: '未登录时应进入登录页',
  );
  await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
  await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
  await tester.pump();
  final button = find.widgetWithText(FilledButton, '登录');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await pumpUntilReal(
    tester,
    () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
    reason: '应穿过真实 Rust 登录进入主壳',
  );
}

Future<void> _openAndVerifyFeature(WidgetTester tester, String label) async {
  final finder = find.text(label).hitTestable();
  await pumpUntilReal(
    tester,
    () => finder.evaluate().isNotEmpty,
    reason: '应找到功能入口「$label」',
  );
  await tester.ensureVisible(finder.first);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(finder.first);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 450));
  expectCleanSettledExperience(tester, screen: '真栈功能页-$label');
  final back = find.byIcon(Icons.arrow_back).hitTestable();
  if (back.evaluate().isNotEmpty) {
    await tester.tap(back.first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
  }
}

void main() {
  testWidgets('真栈闭环：学习/教务/校园多页面遍历 + 校外 WebVPN 网关切换 + 退出登录彻底清空状态', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final env = await tester.runAsync(RealStackTestEnv.create);
    final stack = env!;
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });

    await tester.pumpWidget(stack.buildHost(key: const ValueKey('campus-1')));
    await _loginReal(tester, stack);
    await pumpUntilReal(
      tester,
      () => find.textContaining('Fixture Course').evaluate().isNotEmpty,
      reason: '首页应成功渲染真实课表/考试数据',
    );
    expectCleanSettledExperience(tester, screen: '真栈首页');

    // 1. 从首页快捷入口依次进入课表、成绩、空教室，确认零双转圈、零裸错、可正常返回。
    for (final entry in const <String>['课表', '成绩', '空教室']) {
      await _openAndVerifyFeature(tester, entry);
    }

    // 2. 切换到“学习” tab（课程中心 SPOC+Judge 聚合）。
    await tester.tap(find.text('学习').last);
    await tester.pump(const Duration(milliseconds: 400));
    expectCleanSettledExperience(tester, screen: '真栈学习中心');

    // 3. 切换到“校园” tab，巡检代表性校园服务入口（云打印、健康云、云盘、财务查询）。
    await tester.tap(find.text('校园').last);
    await tester.pump(const Duration(milliseconds: 400));
    expectCleanSettledExperience(tester, screen: '真栈校园页');
    for (final util in const <String>['图书馆云打印', '健康云', '云盘', '财务查询']) {
      await _openAndVerifyFeature(tester, util);
    }

    // 4. 模拟切到校外网络，触发刷新验证不崩溃、不裸露错误。
    await tester.runAsync(
      () => stack.server.setGatewayState(stack.configDir, 'off_campus'),
    );
    await tester.tap(find.text('首页').last);
    await tester.pump(const Duration(milliseconds: 400));
    expectCleanSettledExperience(tester, screen: '真栈校外态首页');

    // 5. 切到“我的” -> “设置” -> 退出登录，确认彻底回到登录页且无主壳残留。
    await tester.tap(find.text('我的').last);
    await pumpUntilReal(
      tester,
      () => find.text('设置').evaluate().isNotEmpty,
      reason: '切到我的页应看到设置入口',
    );
    await tester.tap(find.text('设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    // 验证真实 SQLite 本机缓存体积展示正常（例如 "已占用 xx KB"）。
    await pumpUntilReal(
      tester,
      () => find.textContaining('已占用').evaluate().isNotEmpty,
      reason: '设置页应正常读取并展示真实加密 SQLite 缓存占用大小',
    );
    expectCleanSettledExperience(tester, screen: '真栈设置页');

    // 向下滚动到底部点击“退出登录”。
    await tester.scrollUntilVisible(
      find.text('退出登录'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.text('退出登录').hitTestable().first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final confirm = find.widgetWithText(FilledButton, '退出登录');
    if (confirm.evaluate().isNotEmpty) {
      await tester.tap(confirm.first);
    }
    await pumpUntilReal(
      tester,
      () => find.text('UBAA 登录').evaluate().isNotEmpty,
      reason: '退出登录后应彻底清空会话并返回登录页',
    );
    expect(find.byType(UbaaMainShell), findsNothing);
    expectCleanSettledExperience(tester, screen: '退出登录后登录页');
  });
}
