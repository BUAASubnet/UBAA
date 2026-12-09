import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('生产宿主把清理接到会话与缓存槽位并保留本机账号及已登录首页', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(_Materials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      final account = await accounts.retain('synthetic', retainSession: true);
      final client = FakeBridgeSessionClient(accountId: account.account!.id)
        ..savedSession = true
        ..onProjectHomeTodos = (_) async => const [];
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
      await pumpRecoveryUntil(
        tester,
        () =>
            find.byType(UbaaMainShell).evaluate().isNotEmpty &&
            tester
                .widget<UbaaMainShell>(find.byType(UbaaMainShell))
                .cache
                .canClearBusinessCache,
      );
      var shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(shell.cache.cacheAccountId, account.account!.id);
      expect(shell.cache.canClearBusinessCache, isTrue);
      final usage = await shell.cache.onReadCacheUsage!(
        shell.cache.cacheAccountId!,
      );
      expect(usage.accountId, shell.cache.cacheAccountId);
      final outcome = await shell.cache.onClearBusinessCache!(
        shell.cache.cacheAccountId!,
      );
      expect(outcome.compacted, isTrue);
      await tester.pumpAndSettle();
      shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(shell.user!.username, 'synthetic');
      expect((await accounts.read())!.canRestore, isTrue);
      expect(client.clearBusinessCacheCalls, 1);
      expect(client.logoutCalls, 0);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _Materials implements SecureMaterialTransport {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}
