import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('考试自动进入首页待办并可点击打开已安排考试', (tester) async {
    final client = FakeBridgeSessionClient(accountId: 'synthetic-lazy-home');
    client.remoteDynamicData[const ExamArrangementKey(
      '2026-2027-1',
    )] = const FeatureResult.success(
      details: [
        FeatureDetail(
          title: '合成待办考试',
          presentation: ExamPresentation(
            arranged: true,
            date: '2099-10-25',
            startTime: '10:00',
            endTime: '12:00',
            place: '合成考场',
            seat: '8',
          ),
        ),
      ],
    );
    final bootstrap = sampleBootstrapData(
      accountId: 'synthetic-lazy-home',
      homeTodos: [
        HomeTodo(
          id: 'exam-1',
          feature: FeatureId.exam,
          title: '合成待办考试',
          subtitle: '2099-10-25 10:00',
          statusLabel: '考试',
          timeLabel: '10:00',
          sortTime: DateTime.utc(2099, 10, 25, 10),
          navigation: const FeatureReadNavigation(
            feature: FeatureId.exam,
            query: FeatureQuery(
              view: FeatureQueryView.examArranged,
              term: '2026-2027-1',
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
          bootstrapByAccount: {'synthetic-lazy-home': bootstrap},
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'synthetic-lazy-home',
            username: 'synthetic-lazy-home',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();

    final task = find.widgetWithText(Card, '合成待办考试');
    await tester.ensureVisible(task);
    await tester.tap(task);
    await tester.pumpAndSettle();
    expect(
      client.fetchedDynamicSlots,
      contains(const ExamArrangementKey('2026-2027-1')),
    );
    expect(find.widgetWithText(AppBar, '考试查询'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final feature in [
    FeatureId.grades,
    FeatureId.bykc,
    FeatureId.classroom,
    FeatureId.libbook,
    FeatureId.cgyy,
  ]) {
    testWidgets('${feature.title}首次打开自动读取，返回重进复用结果', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final client = FakeBridgeSessionClient(accountId: 'synthetic-lazy-home');
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(
              id: 'synthetic-lazy-home',
              username: 'synthetic-lazy-home',
            ),
          ),
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await tester.pumpAndSettle();
      UbaaMainShell shell() =>
          tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(shell().reads.snapshots[feature]!.status, FeatureLoadStatus.idle);
      client.fetchedCoreSlots.clear();
      client.fetchedDynamicSlots.clear();

      await openFeature(tester, feature);
      final totalAfterFirstOpen =
          client.fetchedCoreSlots.length + client.fetchedDynamicSlots.length;
      expect(totalAfterFirstOpen, greaterThan(0));
      expect(
        shell().reads.snapshotListenables[feature]!.value.status,
        FeatureLoadStatus.empty,
      );

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await openFeature(tester, feature);
      expect(
        client.fetchedCoreSlots.length + client.fetchedDynamicSlots.length,
        totalAfterFirstOpen,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
