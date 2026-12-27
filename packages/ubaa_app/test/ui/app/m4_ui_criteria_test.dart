import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/app/profile.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart' show LoadingGlyph;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../agenda/support.dart';
import '../support/typed_resources.dart';
import '../support/write_harness.dart';

void main() {
  testWidgets('设置诊断与排障底部仅保留重置网络连接与路由状态且防重入，登录页无路线UI', (tester) async {
    final resetGate = Completer<void>();
    var resetCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UbaaLoginView(
          username: '',
          password: '',
          captcha: '',
          rememberPassword: false,
          autoLogin: false,
          error: null,
          isLoading: false,
          credentialPersistenceAvailable: true,
          onUsernameChanged: (_) {},
          onPasswordChanged: (_) {},
          onCaptchaChanged: (_) {},
          onRememberPasswordChanged: (_) {},
          onAutoLoginChanged: (_) {},
          onSubmit: () {},
          privacyAccepted: true,
          onAcceptPrivacy: () async {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('连接模式'), findsNothing);
    expect(find.text('自动'), findsNothing);
    // 已接受隐私协议时仅保留“记住密码 / 自动登录”两个复选框，不渲染蓝色死复选框，但保留隐私政策入口。
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(find.text('已阅读并同意'), findsOneWidget);
    expect(find.text('《隐私政策》'), findsOneWidget);
    final fieldRect = tester.getRect(find.byType(TextField).first);
    final rememberBoxRect = tester.getRect(find.byType(Checkbox).first);
    final autoLoginTextRect = tester.getRect(find.text('自动登录'));
    expect((rememberBoxRect.left - fieldRect.left).abs(), lessThanOrEqualTo(6));
    expect(
      (fieldRect.right - autoLoginTextRect.right).abs(),
      lessThanOrEqualTo(6),
    );

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'student'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            onResetNetworkRouting: () {
              resetCalls++;
              return resetGate.future;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接模式'), findsNothing);
    // 360px 窄屏整行上下排版后，6 个主题色块在同一行对齐，不再折成 5+1 孤儿圆点。
    final swatchTops = {
      for (final accent in UbaaAccent.values)
        tester.getTopLeft(find.byKey(ValueKey('accent-${accent.name}'))).dy,
    };
    expect(swatchTops, hasLength(1));

    final resetFinder = find.byKey(
      const ValueKey('settings-reset-network-routing'),
    );
    await tester.scrollUntilVisible(
      resetFinder,
      200,
      scrollable: find.byType(Scrollable),
    );
    await tester.pumpAndSettle();
    expect(find.text('诊断与排障'), findsOneWidget);
    expect(find.text('重置网络连接与路由状态'), findsOneWidget);

    await tester.tap(resetFinder);
    await tester.pump();
    expect(
      find.descendant(of: resetFinder, matching: find.byType(LoadingGlyph)),
      findsOneWidget,
    );
    await tester.tap(resetFinder);
    await tester.pump();
    expect(resetCalls, 1);

    resetGate.complete();
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: resetFinder, matching: find.byType(LoadingGlyph)),
      findsNothing,
    );
  });

  testWidgets('AgendaView 在假期/未观测来源时不渲染虚假未完整提示', (tester) async {
    final backend = MemoryAgenda();
    backend.sources.add(
      AgendaSource(
        feature: AgendaFeature.ygdk,
        observations: const [],
        missingScopes: [
          AgendaCacheScope(
            route: ConnectionMode.direct,
            kind: AgendaCacheKind.ygdkOverviewSelection,
          ),
        ],
        unprojectableCount: 0,
      ),
    );
    final service = AgendaService(backend);
    await service.openAccount('student');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 'student',
            term: '2026-1',
            onOpenSchool: (_) {},
            display: AgendaDisplayOptions(now: DateTime(2026, 8, 1)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('未加载完整'), findsNothing);
    expect(find.textContaining('范围不完整'), findsNothing);
  });

  testWidgets('直接写入确认弹窗后提交期间防重入，连点仅执行一次', (tester) async {
    final gate = Completer<ActionResult>();
    var submits = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: fixtureStore(
            FakeBridgeSessionClient()
              ..remoteDynamicData[const CgyyOrdersKey()] = fixtureOrders(
                '研讨室订单',
              ),
          ),
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onCancelCgyy: (_) {
            submits++;
            return gate.future;
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pump();
    // 提交期间防重入。
    expect(submits, 1);
    gate.complete(
      const ActionResult(
        operation: WriteOperation.cgyyCancelOrder,
        success: true,
        message: '已取消',
      ),
    );
    await tester.pumpAndSettle();
    expect(submits, 1);
    expect(find.text('已取消'), findsOneWidget);
  });
}
