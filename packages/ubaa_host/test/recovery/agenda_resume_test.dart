import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  for (final keepAccount in [true, false]) {
    testWidgets(keepAccount ? '同账号前后台恢复后保留日程页并同步修改序号' : '恢复后退出账号切回登录页', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final accounts = await fixtures.widgetAccounts(tester);
      final client = FakeBridgeSessionClient()..savedSession = true;
      final backend = FakeBridgeAdapter(
        openClientFactory: () =>
            client.disposeCalls == 0 ? client : FakeBridgeSessionClient(),
        accountClientFactory: (_, _) => client,
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
          initialDestination: UiDestination.agenda,
        ),
      );
      await accounts.settle(tester);
      await tester.pumpAndSettle();
      expect(find.byType(UbaaMainShell), findsOneWidget);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.agenda.index,
      );

      final beforeSeqCalls = client.checkMutationSeqCalls;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await accounts.settle(tester);
      await tester.pumpAndSettle();
      expect(client.checkMutationSeqCalls, greaterThan(beforeSeqCalls));

      if (!keepAccount) {
        final shell = tester.widget<UbaaMainShell>(
          find.byType(UbaaMainShell, skipOffstage: false),
        );
        await pumpHostLogout(tester, shell.session.onLogout);
        await accounts.settle(tester);
        await tester.pumpAndSettle();
        expect(find.byType(UbaaLoginView), findsOneWidget);
        expect(find.byType(UbaaMainShell), findsNothing);
        await tester.pumpWidget(const SizedBox());
        return;
      }

      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.agenda.index,
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
