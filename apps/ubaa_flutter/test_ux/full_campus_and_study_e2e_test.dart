import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../test/ux/ux_invariants.dart';
import 'support/real_stack_app.dart';

Future<void> _loginReal(WidgetTester tester) async {
  await pumpUntilReal(
    tester,
    () => find.byType(TextField).evaluate().length >= 2,
    reason: '未登录时应进入登录页',
  );
  await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
  await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
  await tester.pump();
  // 首次切到 WebVPN 需要独立认证。合成口令仅由测试宿主的内存凭据库保管。
  await tester.tap(find.text('记住密码'));
  await tester.pump();
  await tester.tap(find.text('自动登录'));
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
  testWidgets('真栈遍历学习、教务和校园，切到校外刷新触发 WebVPN 认证并更新直连考试，退出回到登录页', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final env = await tester.runAsync(RealStackTestEnv.create);
    final stack = env!;
    final network = StreamController<bool>.broadcast();
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await network.close();
      await tester.runAsync(stack.dispose);
    });

    await tester.pumpWidget(
      stack.buildHost(
        key: const ValueKey('campus-1'),
        networkChanges: network.stream,
      ),
    );
    await _loginReal(tester);
    await pumpUntilReal(
      tester,
      () => find.textContaining('Fixture Course').evaluate().isNotEmpty,
      reason: '首页应成功渲染真实课表/考试数据',
    );
    final server = stack.server;
    final original = server.examCourseTitle;
    Finder exam(String title) => find.descendant(
      of: find.byKey(const ValueKey('home-todos')),
      matching: find.text(title),
    );
    await pumpUntilReal(
      tester,
      () => exam(original).evaluate().isNotEmpty,
      reason: '切网前应先看到考试待办',
    );
    const examPath = '/exams.do';
    expect(
      server.requests.any(
        (r) => r.route == 'direct' && Uri.parse(r.url).path.endsWith(examPath),
      ),
      isTrue,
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

    // 4. 校内登录只准备直连。校外下拉时，内网来源需独立认证，考试仍优先直连。
    await tester.runAsync(
      () => server.setGatewayState(stack.configDir, 'off_campus'),
    );
    network.add(true);
    await tester.pump();
    await tester.tap(find.text('首页').last);
    await tester.pump(const Duration(milliseconds: 400));
    expect(exam(original), findsOneWidget);
    const updated = '校外刷新后的考试';
    final beforeRefresh = server.requests.length;
    server.examCourseTitle = updated;
    server.holdPath(examPath);
    await tester.drag(
      find.byKey(const ValueKey('home-scroll')),
      const Offset(0, 450),
    );
    await tester.pump();
    await pumpUntilReal(
      tester,
      () => server.hasPendingRequest(examPath),
      reason: '校外下拉刷新应向模拟学校重读考试',
    );
    expect(exam(original), findsOneWidget);
    expect(exam(updated), findsNothing);
    server.releasePath(examPath);
    await pumpUntilReal(
      tester,
      () => exam(updated).evaluate().isNotEmpty,
      reason: '首页应使用本次校外刷新取得的新考试',
    );
    // 回到首页本身不算主动刷新，单独核对下拉后新增的请求。
    final fresh = server.requests.skip(beforeRefresh);
    await pumpUntilReal(
      tester,
      () => fresh.any(
        (r) =>
            r.route == 'webvpn' &&
            r.method == 'POST' &&
            Uri.parse(r.url).host == 'd.buaa.edu.cn' &&
            Uri.parse(r.unwrappedUrl ?? r.url).path == '/login',
      ),
      reason: '校外刷新应有实际经过 WebVPN 网关的独立认证请求',
    );
    await tester.ensureVisible(exam(updated));
    await tester.pump();
    expect(exam(updated).hitTestable(), findsOneWidget);
    final reads = fresh.where(
      (r) => Uri.parse(r.unwrappedUrl ?? r.url).path.endsWith(examPath),
    );
    expect(reads, isNotEmpty);
    for (final request in reads) {
      expect(request.route, 'direct');
      expect(request.method, 'GET');
      expect(Uri.parse(request.url).host, 'byxt.buaa.edu.cn');
    }
    expect(exam(original), findsNothing);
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
