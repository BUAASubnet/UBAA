import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('从首页进入助手，未配置时可打开模型设置，退出账号后关闭整个助手', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final client = FakeBridgeSessionClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      final entry = find.byTooltip('打开 UBAA 助手');
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await pumpRecoveryUntil(
        tester,
        () => find.text('设置模型服务').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('设置模型服务'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('添加服务').evaluate().isNotEmpty,
      );
      expect(find.text('还没有模型服务'), findsOneWidget);
      client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.text('模型服务'), findsNothing);
      expect(find.text('UBAA 助手'), findsNothing);
    });
  });
}
