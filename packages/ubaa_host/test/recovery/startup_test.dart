import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as recovery;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('首页首帧后无需点击即开始恢复，挂起期间三入口仍可用', (tester) async {
    await tester.runAsync(() async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final materials = syntheticMaterials(
        recovery.MemoryMaterials(),
        tester: tester,
      );
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final schedulePause = AsyncPause();
      final client = FakeBridgeSessionClient()
        ..savedSession = true
        ..corePauseFor = (id) =>
            id == CoreSlotId.scheduleToday ? schedulePause : null;
      final backend = FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await recovery.pumpRecoveryUntil(
        tester,
        () =>
            find.byType(UbaaMainShell).evaluate().isNotEmpty &&
            client.fetchedCoreSlots.contains(CoreSlotId.scheduleToday),
      );
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(find.byTooltip('完成登录'), findsNothing);
      expect(find.byType(UbaaSplashView), findsNothing);
      await tester.tap(find.byKey(const ValueKey<String>('tab-学习')));
      await tester.pump();
      expect(find.byType(UbaaMainShell), findsOneWidget);

      schedulePause.release();
      client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要重新登录'));
      await recovery.pumpRecoveryUntil(
        tester,
        () => find.byTooltip('完成登录').evaluate().isNotEmpty,
      );
      await tester.tap(find.byTooltip('完成登录'));
      await tester.pumpAndSettle();
      expect(find.text('记住密码'), findsOneWidget);
      expect(find.text('自动登录'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
      await tester.enterText(find.byType(TextField).at(1), 'fixture-secret');
      await tester.pump();
      final login = find.widgetWithText(FilledButton, '登录');
      await tester.ensureVisible(login);
      await tester.tap(login);
      await recovery.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isEmpty,
      );
      expect(find.byType(UbaaLoginView), findsNothing);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.study.index,
      );
      expect(find.byType(UbaaMainShell), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('关闭原地重认证表单后释放密码且重开时锁定账号', (tester) async {
    final client = FakeBridgeSessionClient()..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
      ),
    );
    await tester.pump();
    final open = find.byTooltip('完成登录');
    Future<void> finishSheetAnimation() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    Future<void> openForm() async {
      client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要登录'));
      await tester.pump();
      await tester.tap(open);
      await finishSheetAnimation();
    }

    await openForm();
    await tester.enterText(find.byType(TextField).at(1), 'fixture-secret');
    Navigator.of(tester.element(find.byType(UbaaLoginView))).pop<void>();
    await finishSheetAnimation();
    expect(find.byType(UbaaLoginView), findsNothing);

    await openForm();
    final account = tester.widget<TextField>(find.byType(TextField).at(0));
    final password = tester.widget<TextField>(find.byType(TextField).at(1));
    expect(password.controller!.text.isEmpty, isTrue);
    expect(account.controller!.text, 'fixture-user');
    expect(account.readOnly, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('未确认本机账号时安全材料不可用必须显示登录页', (tester) async {
    await tester.runAsync(() async {
      final accounts = SecureLocalAccountStore(
        syntheticMaterials(recovery.MemoryMaterials(), tester: tester),
      );
      var openedAccounts = 0;
      final backend = FakeBridgeAdapter(
        accountClientFactory: (accountId, _) {
          openedAccounts++;
          return FakeBridgeSessionClient(accountId: accountId);
        },
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await recovery.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.byType(UbaaLoginView), findsOneWidget);
      expect(find.byType(UbaaMainShell), findsNothing);
      expect(openedAccounts, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
