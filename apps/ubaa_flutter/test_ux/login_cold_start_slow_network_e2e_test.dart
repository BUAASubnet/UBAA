import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../test/ux/ux_invariants.dart';
import 'support/real_stack_app.dart';

Future<void> _loginAsFixtureUser(
  WidgetTester tester,
  RealStackTestEnv stack,
) async {
  await pumpUntilReal(
    tester,
    () => find.byType(TextField).evaluate().length >= 2,
    reason: '未登录时应展示登录表单',
  );
  await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
  await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
  await tester.pump();
  await tester.tap(find.text('记住密码'));
  await tester.pump();
  final button = find.widgetWithText(FilledButton, '登录');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await pumpUntilReal(
    tester,
    () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
    timeout: const Duration(seconds: 6),
    reason: '输入正确凭据后应穿过真实 Rust CAS 登录进入首页',
    debugInfo: () =>
        'requests=${stack.server.requests.map((r) => '${r.method} ${r.url}').toList()}',
  );
}

void main() {
  testWidgets('真栈闭环：真实 CAS 登录落盘 SQLite，慢网冷启动首页秒出缓存考试并后台 SWR 更新与过期静默重认', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final env = await tester.runAsync(RealStackTestEnv.create);
    final stack = env!;
    final cachedExam = stack.server.examCourseTitle;
    Finder exam(String title) => find.descendant(
      of: find.byKey(const ValueKey('home-todos')),
      matching: find.text(title),
    );
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });

    stack.server.holdPath('/teachingSchedule/detail.do');
    stack.server.holdPath('/exams.do');
    await tester.pumpWidget(stack.buildHost(key: const ValueKey('first')));
    await _loginAsFixtureUser(tester, stack);
    expect(
      find.byKey(const ValueKey('home-schedule-skeleton')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('home-schedule-empty')), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-empty')), findsNothing);
    stack.server.releaseAll();

    await pumpUntilReal(
      tester,
      () => exam(cachedExam).evaluate().isNotEmpty,
      reason: '首次登录后首页应从真实仿真校园服加载并展示考试安排',
    );
    expectCleanSettledExperience(tester, screen: '首次登录首页');

    // 模拟用户杀掉进程后在慢网环境下冷启动：冻结 /exams.do 网络请求。
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    stack.server.requests.clear();
    stack.server.examCourseTitle = 'SWR Fresh Exam 2026';
    stack.server.holdPath('/exams.do');

    await tester.pumpWidget(stack.buildHost(key: const ValueKey('cold')));
    await pumpUntilReal(
      tester,
      () => exam(cachedExam).evaluate().isNotEmpty,
      reason: '慢网冷启动网络未返回前，首页必须从真实加密 SQLite 立即秒出上次缓存的考试',
    );
    expectCleanSettledExperience(tester, screen: '慢网冷启动首帧缓存首页');

    // 确认后台 SWR 确实在请求最新考试数据，放行后无缝更新。
    await pumpUntilReal(
      tester,
      () => stack.server.requests.any((r) => r.url.contains('/exams.do')),
      timeout: const Duration(seconds: 6),
      reason: '冷启动 SWR 应向后端发起 /exams.do 刷新请求',
      debugInfo: () =>
          'cold-start requests=${stack.server.requests.map((r) => '${r.method} ${r.url}').toList()}',
    );
    stack.server.releasePath('/exams.do');
    await pumpUntilReal(
      tester,
      () => exam('SWR Fresh Exam 2026').evaluate().isNotEmpty,
      reason: '慢网返回后，首页应自动由 SWR 无缝更新为最新考试安排',
    );
    expect(exam(cachedExam), findsNothing);
    expectCleanSettledExperience(tester, screen: 'SWR 刷新完成首页');

    // 模拟业务会话过期（BYXT currentUser.do 302 回 SSO），验证静默重认恢复。
    stack.server.requests.clear();
    stack.server.expireByxtCookieRemaining = 1;
    stack.server.examCourseTitle = 'Reauthed Exam 2026';
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await tester.runAsync(() => shell.home.onRefreshHome!());
    await pumpUntilReal(
      tester,
      () => exam('Reauthed Exam 2026').evaluate().isNotEmpty,
      timeout: const Duration(seconds: 6),
      reason: '业务会话过期后刷新首页应由 Rust 自动静默重认并拉回最新数据，不踢回登录页',
      debugInfo: () =>
          'reauth requests=${stack.server.requests.map((r) => '${r.method} ${r.url}').toList()}',
    );
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expectCleanSettledExperience(tester, screen: '过期静默重认后首页');
  });
}
