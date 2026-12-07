import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../test/ux/ux_invariants.dart';
import 'support/real_stack_app.dart';

void main() {
  testWidgets('真栈闭环：冷启动接收真实 AppService 版本更新与公告弹窗，并完成已读持久化', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final env = await tester.runAsync(
      () => RealStackTestEnv.create(
        appVersion: '2.1.0+15',
        appServiceBootstrap: <String, Object?>{
          'schema': 1,
          'update': <String, Object?>{
            'status': 'update_available',
            'latest_version': '2.3.0+30',
            'min_supported_version': '2.0.0',
            'url': 'https://example.invalid/releases',
            'release_notes': '修复考试缓存慢与云盘同步问题。',
          },
          'announcements': <Object?>[
            <String, Object?>{
              'id': '2026-12-07-001',
              'level': 'popup',
              'title': '全栈验证公告',
              'body': '这是来自真实本地 AppService 的公告正文。',
              'confirm_text': '我知道了',
              'starts_at': '2020-01-01T00:00:00+08:00',
              'ends_at': '2099-01-01T00:00:00+08:00',
            },
          ],
        },
      ),
    );
    final stack = env!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });

    await tester.pumpWidget(stack.buildHost());
    await pumpUntilReal(
      tester,
      () => find.textContaining('2.3.0').evaluate().isNotEmpty,
      reason: '冷启动应通过真实 BridgeAppService /v1/bootstrap 弹出版本更新日志弹窗',
    );
    expectCleanSettledExperience(tester, screen: '版本更新弹窗');
    expect(find.textContaining('修复考试缓存慢与云盘同步问题'), findsOneWidget);

    await tester.tap(find.text('稍后'));
    await pumpUntilReal(
      tester,
      () => find.text('全栈验证公告').evaluate().isNotEmpty,
      reason: '关闭更新弹窗后应顺序弹出真实公告弹窗',
    );
    expectCleanSettledExperience(tester, screen: '系统公告弹窗');
    expect(find.text('这是来自真实本地 AppService 的公告正文。'), findsOneWidget);

    await tester.tap(find.text('我知道了'));
    await pumpUntilReal(
      tester,
      () => find.text('全栈验证公告').evaluate().isEmpty,
      reason: '确认公告后弹窗应关闭',
    );

    final persisted = await tester.runAsync(
      () => stack.appServiceBackend.appServiceState(),
    );
    expect(persisted!.announcements, isEmpty);
    expect(stack.server.appServicePaths, contains('/v1/bootstrap'));
  });

  testWidgets('真栈闭环：真实 AppService 返回强制更新时门禁生效并阻止向学校发请求', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final env = await tester.runAsync(
      () => RealStackTestEnv.create(
        appVersion: '1.9.0+9',
        appServiceBootstrap: <String, Object?>{
          'schema': 1,
          'update': <String, Object?>{
            'status': 'update_required',
            'latest_version': '2.3.0+30',
            'min_supported_version': '2.0.0',
            'url': 'https://example.invalid/releases',
            'release_notes': '必须升级到 2.3.0。',
          },
          'announcements': <Object?>[],
        },
      ),
    );
    final stack = env!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });

    await tester.pumpWidget(stack.buildHost());
    await pumpUntilReal(
      tester,
      () => stack.server.appServicePaths.contains('/v1/bootstrap'),
      reason: '冷启动应拉取真实 /v1/bootstrap 获取强制更新门禁',
    );
    final view = await tester.runAsync(
      () => stack.appServiceBackend.appServiceState(),
    );
    expect(view!.update?.gateActive, isTrue);

    await pumpUntilReal(
      tester,
      () => find.byType(TextField).evaluate().length >= 2,
      reason: '未登录时应进入登录页',
    );
    await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await pumpUntilReal(
      tester,
      () =>
          find.textContaining('更新').evaluate().isNotEmpty ||
          stack.server.requests.isNotEmpty,
      reason:
          '强更门禁激活后尝试登录应被 Rust 阻止并提示升级；当前文本：'
          '${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().toList()}',
    );
    expectCleanSettledExperience(tester, screen: '强制更新门禁登录阻断');
    expect(find.byType(UbaaMainShell), findsNothing);
    expect(stack.server.requests, isEmpty, reason: '强制更新门禁下绝不能向学校发任何网络请求');
  });
}
