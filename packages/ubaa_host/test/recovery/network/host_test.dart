import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('宿主网络提示通知会话恢复连接与重验，后台停订阅，销毁后不再回调', (tester) async {
    final events = StreamController<bool>.broadcast();
    final accounts = await fixtures.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        networkChanges: events.stream,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    final startupCoreReads = client.fetchedCoreSlots.length;
    expect(startupCoreReads, greaterThan(0));
    expect(events.hasListener, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(events.hasListener, isFalse);
    events.add(true);
    await tester.pump(const Duration(minutes: 1));
    expect(client.networkChangedCalls, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(events.hasListener, isTrue);
    final resumedSeqCalls = client.checkMutationSeqCalls;
    expect(resumedSeqCalls, greaterThan(0));

    events.add(false);
    await tester.pump();
    expect(
      tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .home
          .homeStateListenable!
          .value
          .offline,
      isTrue,
    );

    client.onFetchCoreSlot = (id, _, _) async => null;
    events.add(true);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .home
          .homeStateListenable!
          .value
          .offline,
      isFalse,
    );
    expect(client.networkChangedCalls, [true]);

    await tester.pumpWidget(const SizedBox());
    expect(events.hasListener, isFalse);
    events.add(true);
    await tester.pump(const Duration(minutes: 10));
    expect(client.networkChangedCalls, [true]);
    await events.close();
  });
}
