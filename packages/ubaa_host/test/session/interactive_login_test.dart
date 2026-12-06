import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as offline;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('登录挂起期间展示加载态，完成后进入主页且无路线 UI', (tester) async {
    await tester.binding.setSurfaceSize(const Size(950, 1300));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final loginPause = AsyncPause();
    final client = FakeBridgeSessionClient()..loginPause = loginPause;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('连接模式'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, '学号'),
      'synthetic-account',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '密码'),
      'synthetic-password',
    );
    await tester.pump();
    await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pump();
    await loginPause.reached;

    expect(
      tester.widget<UbaaLoginView>(find.byType(UbaaLoginView)).isLoading,
      isTrue,
    );
    loginPause.release();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('需要人工验证的离线首页可原位完成登录，保留导航并更新本地账号凭证', (tester) async {
    await tester.runAsync(() async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final materials = syntheticMaterials(
        offline.MemoryMaterials(),
        tester: tester,
      );
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      final before = await accounts.retain(
        'synthetic-account',
        retainSession: true,
      );
      final originalKey = await accounts.cacheKey(before.account!);
      final vault = PlatformCredentialVault(
        store: MaterialCredentialStore(materials),
      );
      final client = FakeBridgeSessionClient(accountId: 'synthetic-account')
        ..savedSession = true;
      final backend = FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
          credentialVault: vault,
        ),
      );
      await offline.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );

      client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要人工验证'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('完成登录'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('tab-校园')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('完成登录'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, '学号'),
        'synthetic-account',
      );
      await tester.enterText(
        find.widgetWithText(TextField, '密码'),
        'synthetic-password',
      );
      await tester.tap(find.text('记住密码'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilledButton, '登录'));
      await tester.tap(find.widgetWithText(FilledButton, '登录'));
      await offline.pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isEmpty,
      );

      expect(find.byType(UbaaLoginView), findsNothing);
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.campus.index,
      );
      expect((await accounts.read())!.canRestore, isTrue);
      expect((await accounts.read())!.account!.username, 'synthetic-account');
      expect((await accounts.read())!.account!.id, before.account!.id);
      expect(await accounts.cacheKey(before.account!), originalKey);
      expect(
        (await accounts.read())!.generation,
        greaterThan(before.generation),
      );
      expect((await vault.read())!.username, 'synthetic-account');
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('登录失败展示领域错误并允许修改输入重试', (tester) async {
    final client = FakeBridgeSessionClient()
      ..loginError = const BackendException(
        UbaaErrorCode.authenticationRequired,
      );
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.widgetWithText(TextField, '学号'), 'u1');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'bad-pass');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsNothing);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(
      tester.widget<UbaaLoginView>(find.byType(UbaaLoginView)).error,
      isNotNull,
    );

    client.loginError = null;
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'good-pass');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });
}
