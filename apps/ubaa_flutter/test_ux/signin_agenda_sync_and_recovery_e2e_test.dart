import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../test/ux/ux_invariants.dart';
import 'support/real_stack_app.dart';
import 'support/real_stack_settings.dart';

Future<void> _loginToHome(WidgetTester tester, RealStackTestEnv stack) async {
  await pumpUntilReal(
    tester,
    () => find.byType(TextField).evaluate().length >= 2,
    reason: '应进入登录页',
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
    reason: '应穿过真实 Rust 登录进入主壳',
    debugInfo: () =>
        'requests=${stack.server.requests.map((r) => '${r.method} ${r.url}').toList()}',
  );
}

Future<void> _expectSharedAccountRevocation(RealStackTestEnv stack) async {
  final root = stack.configDir.path;
  final accounts = stack.localAccountStore;
  final state = (await accounts.read())!;
  expect(await File('$root/materials.lock').exists(), isTrue);
  expect(await File('$root/transaction.v1').readAsString(), 'UBAA1:C');
  expect(
    await File('$root/account-generation.v1').readAsString(),
    'UBAA1:${state.generation}',
  );
  final scope = await BridgeSharedAccount.capture(
    directory: root,
    generation: BigInt.from(state.generation),
    retainSession: state.canRestore,
  );
  try {
    final agenda = await BridgeAgendaStore.openShared(
      configDir: root,
      accountId: state.account!.id,
      scope: scope,
    );
    try {
      expect(await agenda.unsyncedCount(), 1);
      await accounts.signOut();
      await expectLater(
        agenda.unsyncedCount(),
        throwsA(
          isA<BridgeAgendaError>().having(
            (error) => error.failure,
            '失败类别',
            BridgeAgendaFailure.superseded,
          ),
        ),
      );
    } finally {
      agenda.dispose();
    }
  } finally {
    scope.dispose();
  }
}

void main() {
  testWidgets('真栈闭环：日程新建与重启 SQLite 持久化、设置页统计开关与本机缓存管理、断网复网与退出登录隔离', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final network = StreamController<bool>.broadcast();
    final env = await tester.runAsync(RealStackTestEnv.create);
    final stack = env!;
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await network.close();
      await tester.runAsync(stack.dispose);
    });

    await tester.pumpWidget(
      stack.buildHost(
        key: const ValueKey('agenda-session-1'),
        networkChanges: network.stream,
      ),
    );
    await _loginToHome(tester, stack);
    await pumpUntilReal(
      tester,
      () => find.text(stack.server.examCourseTitle).evaluate().isNotEmpty,
      reason: '首页应成功拉取并落盘真实考试缓存',
    );
    expectCleanSettledExperience(tester, screen: '主壳首页');

    // 1. 切换到日程 tab，新建真实日程并验证穿过 Rust BridgeAgendaStore SQLite 持久化。
    await tester.tap(find.text('日程').last);
    await pumpUntilReal(
      tester,
      () => find.byType(FloatingActionButton).evaluate().isNotEmpty,
      reason: '切到日程 tab 后应看到新建日程入口',
    );
    expectCleanSettledExperience(tester, screen: '日程页');
    await tester.tap(find.byType(FloatingActionButton).first);
    await pumpUntilReal(
      tester,
      () => find.text('保存事项').evaluate().isNotEmpty,
      reason: '点击新建日程应弹出编辑器',
    );
    await tester.enterText(find.byType(TextField).first, '真栈持久化日程');
    await tester.pump();
    await tester.ensureVisible(find.text('保存事项'));
    await tester.tap(find.text('保存事项'));
    await pumpUntilReal(
      tester,
      () => find.text('真栈持久化日程').evaluate().isNotEmpty,
      reason: '保存日程后应立即显示在真实日程列表中',
    );
    expectCleanSettledExperience(tester, screen: '保存日程后');

    // 等待编辑器底部表单完全退场，再切换到底栏“我的”。
    await pumpUntilReal(
      tester,
      () => find.text('保存事项').evaluate().isEmpty,
      reason: '保存后日程编辑器应关闭',
    );
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('我的').last);
    await pumpUntilReal(
      tester,
      () => find.byKey(const ValueKey('me-profile')).evaluate().isNotEmpty,
      reason: '切到我的页应能看到账号信息',
    );
    expectCleanSettledExperience(tester, screen: '我的页');
    await openRealCacheSettings(tester);
    final telemetryTile = find.byKey(
      const ValueKey('settings-product-telemetry'),
    );
    expect(
      find.descendant(of: telemetryTile, matching: find.text('产品改进统计')),
      findsOneWidget,
      reason: '设置页必须接通真实 BridgeAppService 产品改进统计开关',
    );
    expectCleanSettledExperience(tester, screen: '设置页');
    final beforeTelemetry = await tester.runAsync(
      () => stack.appServiceBackend.appServiceState(),
    );
    final telemetrySwitch = find.descendant(
      of: telemetryTile,
      matching: find.byType(Switch),
    );
    await tester.ensureVisible(telemetryTile);
    await pumpUntilReal(tester, () {
      if (telemetrySwitch.evaluate().isEmpty) return false;
      return tester.widget<Switch>(telemetrySwitch).value ==
          beforeTelemetry!.telemetryEnabled;
    }, reason: '设置页产品改进开关初态必须与 Rust AppService SQLite 一致');
    expect(telemetrySwitch.hitTestable(), findsOneWidget);
    await tester.tap(telemetrySwitch);
    await pumpUntilReal(tester, () {
      final widget = tester.widget<Switch>(telemetrySwitch);
      return widget.value != beforeTelemetry!.telemetryEnabled;
    }, reason: '点击产品改进开关后 UI 应更新');
    final afterTelemetry = await tester.runAsync(
      () => stack.appServiceBackend.appServiceState(),
    );
    expect(
      afterTelemetry!.telemetryEnabled,
      isNot(beforeTelemetry!.telemetryEnabled),
      reason: '切换产品改进开关必须真实持久化到 Rust AppService SQLite',
    );

    // 3. 复查当前登录账号的本机缓存占用，保留业务缓存供断网和重启恢复。
    final owner = (await tester.runAsync(stack.localAccountStore.read))!
        .account!
        .id;
    final cache = tester
        .widget<UbaaMainShell>(find.byType(UbaaMainShell))
        .cache;
    expect(cache.cacheAccountId == owner, isTrue);
    final usage = find.textContaining('已占用');
    await tester.ensureVisible(usage);
    await tester.pump();
    expect(usage.hitTestable(), findsOneWidget);
    expectCleanSettledExperience(tester, screen: '设置页本机缓存区');

    // 4. 模拟断网与复网，验证不崩溃、不裸露错误。
    stack.server.failAllNetwork = true;
    network.add(false);
    await tester.pump(const Duration(milliseconds: 200));
    expectCleanSettledExperience(tester, screen: '断网态');

    stack.server.failAllNetwork = false;
    network.add(true);
    await tester.pump(const Duration(milliseconds: 200));
    expectCleanSettledExperience(tester, screen: '复网态');

    // 5. 重启宿主，确认刚刚创建的真实日程仍在加密 SQLite 中。
    await tester.pumpWidget(const SizedBox());
    await stack.settleMaterials(tester);
    await tester.pumpWidget(
      stack.buildHost(
        key: const ValueKey('agenda-session-2'),
        networkChanges: network.stream,
      ),
    );
    await pumpUntilReal(
      tester,
      () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      reason: '重启后应自动恢复已登录账号进入主壳',
    );
    await tester.tap(find.text('日程').last);
    await pumpUntilReal(
      tester,
      () => find.text('真栈持久化日程').evaluate().isNotEmpty,
      reason: '冷启动重启后真实日程必须从 Rust BridgeAgendaStore SQLite 恢复',
    );
    expectCleanSettledExperience(tester, screen: '重启恢复后的日程页');
    // 日程首帧可能先于助手的账号配置读取。先排空材料锁等待，再由另一端撤销账号。
    await stack.settleMaterials(tester);
    await tester.runAsync(() => _expectSharedAccountRevocation(stack));
  });
}
