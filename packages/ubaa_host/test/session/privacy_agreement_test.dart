import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

const _acceptedPrivacyVersionKey =
    'flutter.ubaa.preferences.accepted_privacy_version';

void main() {
  testWidgets('拒绝启动同意后保留凭据且不自动登录', (tester) async {
    final vault = MemoryCredentialVault(
      initial: const Credential(
        username: 'fixture-user',
        password: 'fixture-password',
        autoLogin: true,
      ),
    );
    var loginCount = 0;
    final client = FakeBridgeSessionClient()
      ..onWrite = null
      ..loginPause = null;
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) {
        loginCount++;
        return client;
      },
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: adapter,
        credentialVault: vault,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: MemoryPreferenceValues(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('隐私政策'), findsOneWidget);
    expect(loginCount, 0);
    await tester.tap(find.widgetWithText(TextButton, '不同意'));
    await tester.pumpAndSettle();

    expect(loginCount, 0);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(vault.hasValue, isTrue);
  });

  testWidgets('旧版本重新询问，接受后继续恢复会话并在重启时复用记录', (tester) async {
    final prefs = MemoryPreferenceValues();
    await prefs.write(_acceptedPrivacyVersionKey, '1');
    final accounts = await widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: prefs,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('隐私政策'), findsOneWidget);
    expect(client.fetchedCoreSlots, isEmpty);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(client.fetchedCoreSlots, isNotEmpty);
    expect(
      await prefs.read(_acceptedPrivacyVersionKey),
      bundledPrivacyPolicy.version.toString(),
    );

    final restartedClient = FakeBridgeSessionClient()..savedSession = true;
    final restarted = FakeBridgeAdapter(
      openClientFactory: () => restartedClient,
      accountClientFactory: (_, _) => restartedClient,
    );
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey('restarted'),
        backend: restarted,
        localAccountStore: accounts,
        preferenceValues: prefs,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    expect(find.text('隐私政策'), findsNothing);
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });

  testWidgets('未同意隐私时推迟首屏在线重验证，确认登录同意后写入版本标记', (tester) async {
    final prefs = MemoryPreferenceValues();
    final client = FakeBridgeSessionClient();
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: prefs,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(client.fetchedCoreSlots, isEmpty);
    await tester.enterText(find.widgetWithText(TextField, '学号'), 'fixture-u');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'fixture-p');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(find.text('请阅读并同意《隐私政策》后使用 UBAA。'), findsOneWidget);
    await tester.tap(find.text('同意'));
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(
      await prefs.read(_acceptedPrivacyVersionKey),
      bundledPrivacyPolicy.version.toString(),
    );
  });
}
