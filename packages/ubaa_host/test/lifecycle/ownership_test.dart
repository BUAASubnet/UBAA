import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  for (final background in [
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.detached,
  ]) {
    testWidgets('${background.name} 返回前台复用 Bridge 会话并重验可见过期槽位', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final accounts = await widgetAccounts(tester);
      final client = FakeBridgeSessionClient()..savedSession = true;
      var created = 0;
      await tester.pumpWidget(
        buildTestHost(
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
          backendFactory: () {
            created++;
            return FakeBridgeAdapter(
              openClientFactory: () => client,
              accountClientFactory: (_, _) => client,
            );
          },
        ),
      );
      await accounts.settle(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('tab-学习')));
      await tester.pumpAndSettle();
      client.fetchedCoreSlots.clear();
      await tester.pump(const Duration(hours: 1));

      await cycle(tester, background);
      await tester.pumpAndSettle();
      expect(created, 1);
      expect(client.disposeCalls, 0);
      expect(client.fetchedCoreSlots, isNotEmpty);
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        UiDestination.study.index,
      );

      final readsAfter = client.fetchedCoreSlots.length;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(client.fetchedCoreSlots.length, readsAfter);

      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      expect(client.disposeCalls, 1);
    });
  }

  testWidgets('登录挂起期间返回前台，完成后进入主页且不丢当前实例', (tester) async {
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
      ),
    );
    await tester.pumpAndSettle();
    final view = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    view.onUsernameChanged('fixture-user');
    view.onPasswordChanged('synthetic-password');
    view.onSubmit();
    await loginPause.reached;
    await cycle(tester, AppLifecycleState.paused);
    expect(client.disposeCalls, 0);
    loginPause.release();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(client.disposeCalls, 0);
    await tester.pumpWidget(const SizedBox());
  });
}

Future<void> cycle(WidgetTester tester, AppLifecycleState background) async {
  final states = <AppLifecycleState>[
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    if (background != AppLifecycleState.hidden) AppLifecycleState.paused,
    if (background == AppLifecycleState.detached) AppLifecycleState.detached,
    if (background != AppLifecycleState.detached) ...[
      if (background == AppLifecycleState.paused) AppLifecycleState.hidden,
      AppLifecycleState.inactive,
    ],
    AppLifecycleState.resumed,
  ];
  for (final state in states) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
}
