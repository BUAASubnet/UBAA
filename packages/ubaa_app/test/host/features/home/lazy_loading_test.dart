import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('考试自动进入首页待办并可点击打开已安排考试', (tester) async {
    final client = FakeBridgeSessionClient(accountId: 'synthetic-lazy-home');
    client.remoteDynamicData[const ExamArrangementKey(
      '2026-2027-1',
    )] = const ReadResult<ExamArrangement>(
      data: ExamArrangement(
        arranged: [
          Exam(
            courseName: '合成待办考试',
            examDate: '2099-10-25',
            startTime: '10:00',
            endTime: '12:00',
            examPlace: '合成考场',
            examSeatNo: '8',
          ),
        ],
        notArranged: [],
      ),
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
          navigation: const OpenFeatureRootTarget(
            feature: FeatureId.exam,
            term: '2026-2027-1',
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
      expect(
        client.fetchedDynamicSlots.where(
          (key) => switch (feature) {
            FeatureId.bykc => key is BykcCoursesKey,
            FeatureId.classroom => key is ClassroomsKey,
            FeatureId.libbook => key is LibbookLibrariesKey,
            FeatureId.cgyy => key is CgyySitesKey,
            FeatureId.grades =>
              key is GradesTermKey || key is GradesOverviewKey,
            _ => false,
          },
        ),
        isEmpty,
      );
      if (feature == FeatureId.grades)
        expect(client.fetchedCoreSlots, isNot(contains(CoreSlotId.grades)));
      client.fetchedCoreSlots.clear();
      client.fetchedDynamicSlots.clear();

      await openFeature(tester, feature);
      final totalAfterFirstOpen =
          client.fetchedCoreSlots.length + client.fetchedDynamicSlots.length;
      expect(totalAfterFirstOpen, greaterThan(0));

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
