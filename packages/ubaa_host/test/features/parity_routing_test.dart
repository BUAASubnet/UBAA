import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('HostSessionBindings 与 FeatureAccess 补齐各业务查询键与能力接线', (
    tester,
  ) async {
    final client = FakeBridgeSessionClient(accountId: 'acc-parity')
      ..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'acc-parity',
            username: '22370001',
          ),
        ),
        credentialVault: MemoryCredentialVault(),
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    client.fetchedCoreSlots.clear();
    client.fetchedDynamicSlots.clear();

    await shell.reads.onFeatureQuery!(
      FeatureId.cgyy,
      const FeatureQuery(view: FeatureQueryView.summary),
    );
    expect(client.fetchedDynamicSlots, contains(const CgyySitesKey()));
    expect(client.fetchedDynamicSlots.whereType<CgyyDayKey>(), isEmpty);

    await shell.reads.onFeatureQuery!(
      FeatureId.ygdk,
      const FeatureQuery(view: FeatureQueryView.summary, fullRefresh: true),
    );
    expect(client.fetchedDynamicSlots.whereType<YgdkRecordsKey>(), isNotEmpty);
    client.fetchedCoreSlots.clear();
    await shell.home.onRetryHomeSource!(FeatureId.ygdk);
    expect(client.fetchedCoreSlots, contains(CoreSlotId.ygdk));

    await shell.reads.onFeatureQuery!(
      FeatureId.bykc,
      const FeatureQuery(view: FeatureQueryView.bykcStatistics),
    );
    await shell.reads.onFeatureQuery!(
      FeatureId.bykc,
      const FeatureQuery(view: FeatureQueryView.bykcProfile),
    );
    await shell.reads.onFeatureQuery!(
      FeatureId.bykc,
      const FeatureQuery(
        view: FeatureQueryView.bykcChosenCourses,
        courseId: '42',
      ),
    );
    expect(
      client.fetchedDynamicSlots,
      containsAll(<DynamicResourceKey>[
        const BykcStatisticsKey(),
        const BykcProfileKey(),
        const BykcChosenDetailKey(42),
      ]),
    );

    expect(shell.details.signinAccess.fetchQr, isNotNull);
    expect(shell.details.signinAccess.checkStatus, isNotNull);
    expect(shell.details.cgyyAccess.loadPurposes, isNotNull);
    expect(shell.details.cgyyAccess.openLockDisplay, isNotNull);
    expect(shell.details.cgyyAccess.readLockDisplay, isNotNull);
    expect(shell.details.ygdkAccess.publishReminder, isNotNull);

    await tester.pumpWidget(const SizedBox());
  });
}
