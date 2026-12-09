import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  test('重新进入借阅页复用未过期的借阅列表', () async {
    const book = LibraryLoan(id: 'loan-1', title: '合成书目');
    final client = FakeBridgeSessionClient()
      ..remoteDynamicData[const LibraryLoansKey()] = const [book];
    final session = AppSession(
      configDir: '/tmp/ubaa-loan-wiring',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    final bindings = HostSessionBindings(session: session);
    addTearDown(bindings.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);

    expect(await bindings.readLibraryLoans(), [book]);
    expect(await bindings.readLibraryLoans(), [book]);
    expect(client.fetchedDynamicSlots, [const LibraryLoansKey()]);
    const renewed = LibraryLoan(id: 'loan-1', title: '合成书目', renewTimes: 2);
    client.remoteDynamicData[const LibraryLoansKey()] = const [renewed];
    expect(await bindings.readLibraryLoans(forceRefresh: true), [renewed]);
    expect(client.fetchedDynamicSlots, [
      const LibraryLoansKey(),
      const LibraryLoansKey(),
    ]);
  });

  testWidgets('我的页面绑定 portalIdentity、networkUsage 并随 campusProfile 到位更新姓名学院', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final profilePause = AsyncPause();
    final fetchedAt = DateTime.utc(2026, 9, 21, 10, 0);
    final client = FakeBridgeSessionClient(accountId: 'acc-me')
      ..savedSession = true
      ..activateSnapshot = sampleBootstrapData(
        accountId: 'acc-me',
        fetchedAt: fetchedAt,
      )
      ..corePauseFor = ((id) =>
          id == CoreSlotId.campusProfile ? profilePause : null)
      ..remoteCoreData[CoreSlotId.campusProfile] = const UserSummary(
        username: '22379999',
        displayName: '张三丰',
        schoolId: '22379999',
        department: '计算机学院',
        idCardTypeName: '本科生',
      )
      ..remoteCoreData[CoreSlotId.portalIdentity] = PortalIdentity(
        identity: '全日制本科生',
        department: '计算机学院',
        fetchedAt: fetchedAt,
      )
      ..remoteCoreData[CoreSlotId.campusMetrics] = CampusMetrics(
        cardBalance: CampusMetricValue(
          const CampusAmount(value: '88.50', unit: '元'),
          fetchedAt: fetchedAt,
        ),
        networkBalance: CampusMetricValue(
          const CampusAmount(value: '20.00', unit: '元'),
          fetchedAt: fetchedAt,
        ),
        unreadMail: CampusMetricValue(2, fetchedAt: fetchedAt),
        borrowedBooks: CampusMetricValue(1, fetchedAt: fetchedAt),
        cloudStorageRemaining: CampusMetricValue(
          const CampusAmount(value: '100', unit: 'GB'),
          fetchedAt: fetchedAt,
        ),
      )
      ..remoteCoreData[CoreSlotId.networkUsage] = NetworkUsage(
        products: const [
          NetworkProductUsage(
            productName: '默认免费套餐',
            used: CampusAmount(value: '12.5', unit: 'GB'),
            freeRemaining: CampusAmount(value: '37.5', unit: 'GB'),
          ),
        ],
        fetchedAt: fetchedAt,
      );

    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'acc-me',
            username: '22379999',
          ),
        ),
        credentialVault: MemoryCredentialVault(),
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.me,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await profilePause.reached;
    profilePause.release();
    await tester.pumpAndSettle();

    expect(find.text('张三丰'), findsOneWidget);
    expect(find.text('全日制本科生'), findsOneWidget);
    expect(find.text('计算机学院'), findsOneWidget);
    expect(find.text('默认免费套餐'), findsOneWidget);
    expect(find.textContaining('88.50'), findsOneWidget);
    expect(find.text('暂无流量数据'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
