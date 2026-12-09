import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('登录后手动刷新首页与前台恢复会同步修改序号且无路线状态', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = FakeBridgeSessionClient(accountId: 'synthetic-school');
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.agenda,
      ),
    );
    await tester.pumpAndSettle();

    final login = tester.widget<UbaaLoginView>(find.byType(UbaaLoginView));
    login.onUsernameChanged('synthetic-school');
    login.onPasswordChanged('synthetic-password');
    login.onSubmit();
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(find.text('连接模式'), findsNothing);
    await tester.pumpAndSettle();
    client.fetchedCoreSlots.clear();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.reads.onRefresh();
    await tester.pumpAndSettle();
    expect(
      client.fetchedCoreSlots,
      containsAll([CoreSlotId.scheduleToday, CoreSlotId.homeTodos]),
    );

    final seqBefore = client.checkMutationSeqCalls;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(client.checkMutationSeqCalls, greaterThan(seqBefore));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首页刷新等待核心槽位保存完成后才返回', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final gate = AsyncPause();
    var released = false;
    void releaseGate() {
      if (released) return;
      released = true;
      gate.release();
    }

    addTearDown(releaseGate);
    final client = FakeBridgeSessionClient(accountId: 'synthetic-school')
      ..savedSession = true
      ..corePauseFor = (id) => id == CoreSlotId.scheduleToday ? gate : null;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'synthetic-school',
            username: 'synthetic-school',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pump();
    releaseGate();
    await tester.pumpAndSettle();

    final secondPause = AsyncPause();
    client.corePauseFor = (id) =>
        id == CoreSlotId.scheduleToday ? secondPause : null;
    var completed = false;
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final refresh = shell.reads.onRefresh().then((_) {
      completed = true;
    });
    await secondPause.reached;
    expect(completed, isFalse);
    secondPause.release();
    await refresh;
    await tester.pumpAndSettle();
    expect(completed, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
}
