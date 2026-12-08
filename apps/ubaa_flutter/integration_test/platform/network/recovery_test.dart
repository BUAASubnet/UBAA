import 'package:ubaa_test_support/privacy.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../../../../packages/ubaa_host/test/support/host_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('原生接口只读枚举可用，脱敏宿主网络提示后原位恢复', (tester) async {
    await tester.runAsync(() async {
      // 只验证系统枚举可调用，不输出地址，不把接口存在当学校可达证据。
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
      );
      expect(interfaces, isA<List<NetworkInterface>>());

      final events = StreamController<bool>.broadcast();
      var failNetwork = true;
      final client = FakeBridgeSessionClient()
        ..onFetchCoreSlot = (id, forceRefresh, cancellation) async {
          if (failNetwork) {
            throw const BackendException(UbaaErrorCode.networkError);
          }
          return null;
        };
      final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
      await tester.pumpWidget(
        buildTestHost(
          backend: adapter,
          preferenceValues: acceptedPrivacyPreferences(),
          localAccountStore: await savedAccounts(),
          credentialVault: MemoryCredentialVault(),
          networkChanges: events.stream,
        ),
      );
      await pumpRecoveryUntil(tester, () => client.fetchedCoreSlots.isNotEmpty);
      expect(find.byType(UbaaMainShell), findsOneWidget);

      events.add(false);
      await pumpRecoveryUntil(
        tester,
        () => tester
            .widget<UbaaMainShell>(find.byType(UbaaMainShell))
            .home
            .homeStateListenable!
            .value
            .offline,
      );

      final readsBeforeRecovery = client.fetchedCoreSlots.length;
      failNetwork = false;
      events.add(true);
      await pumpRecoveryUntil(
        tester,
        () =>
            client.networkChangedCalls.contains(true) &&
            client.fetchedCoreSlots.length > readsBeforeRecovery &&
            !tester
                .widget<UbaaMainShell>(find.byType(UbaaMainShell))
                .home
                .homeStateListenable!
                .value
                .offline,
        settle: false,
      );
      expect(client.networkChangedCalls, contains(true));
      expect(find.byType(UbaaMainShell), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await events.close();
    });
  });
}
