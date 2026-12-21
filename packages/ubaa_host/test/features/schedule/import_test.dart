import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/features/schedule/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('课表保存超出容量时保留学期进度和失败原因', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.importedSchedule) {
        client.emitEvent(
          const ScheduleImportProgressEvent(
            term: 'selected',
            completedWeeks: 12,
            totalWeeks: 12,
          ),
        );
        throw const BackendException(
          UbaaErrorCode.internalError,
          cacheFailure: CacheMaintenanceFailure.capacity,
          resolvedRoute: ConnectionMode.direct,
        );
      }
      return client.remoteCoreData[id];
    };
    ScheduleDetailAccess access() => tester
        .widget<UbaaMainShell>(find.byType(UbaaMainShell))
        .details
        .scheduleAccess;
    await expectLater(access().onSave!('selected'), throwsA(isA<UiError>()));
    await tester.pumpAndSettle();
    final state = access().imports['selected']!;
    expect(state.status, ScheduleImportStatus.failed);
    expect(state.progress!.saveFailure, CacheMaintenanceFailure.capacity);
    expect(state.progress!.completedWeeks, 12);
    expect(state.progress!.totalWeeks, 12);
    expect(state.progress!.finished, isTrue);
    expect(state.progress!.route, ConnectionMode.direct);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('生产宿主将课表读取和导入能力接到课表页', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        const FeatureResult.success(
          details: [
            FeatureDetail(
              title: '合成学期',
              presentation: TermPresentation(
                code: 'selected',
                selected: true,
                index: 0,
              ),
            ),
          ],
        );
    const weeksResult = FeatureResult.success(
      details: [
        FeatureDetail(
          title: '合成第3周',
          presentation: WeekPresentation(
            requestTerm: 'selected',
            responseTerm: 'selected',
            number: 3,
            current: true,
            startDate: '2026-09-21',
            endDate: '2026-09-27',
          ),
        ),
      ],
    );
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = weeksResult;
    client.remoteDynamicData[const ScheduleWeeksKey('selected')] = weeksResult;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        initialDestination: UiDestination.study,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.schedule);

    final page = tester.widget<ScheduleDetailView>(
      find.byType(ScheduleDetailView),
    );

    final terms = await page.access.loadTerms!(true);
    expect(terms.details.single.title, '合成学期');
    final weeks = await page.access.loadWeeks!('selected', true);
    expect(weeks.details.single.title, '合成第3周');
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.importedSchedule) {
        throw const BackendException(UbaaErrorCode.internalError);
      }
      return client.remoteCoreData[id];
    };
    await expectLater(page.access.onSave!('selected'), throwsA(isA<UiError>()));
    await tester.pumpAndSettle();
    expect(find.text('课表刷新失败，请重试'), findsOneWidget);
    client.onFetchCoreSlot = null;
    client.remoteImportedSchedules['selected'] = const [
      CourseHubWeek(startDate: '2026-09-21', endDate: '2026-09-27', slots: []),
    ];
    final failedShell = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final progressPause = AsyncPause();
    client.corePauseFor = (id) =>
        id == CoreSlotId.importedSchedule ? progressPause : null;
    final saving = failedShell.details.scheduleAccess.onSave!('selected');
    await progressPause.reached;
    client.emitEvent(
      const ScheduleImportProgressEvent(
        term: 'other',
        completedWeeks: 9,
        totalWeeks: 9,
      ),
    );
    client.emitEvent(
      const ScheduleImportProgressEvent(
        term: 'selected',
        completedWeeks: 3,
        totalWeeks: 12,
      ),
    );
    await tester.pump();
    final importingShell = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final progress =
        importingShell.details.scheduleAccess.imports['selected']?.progress;
    expect(progress?.completedWeeks, 3);
    expect(progress?.totalWeeks, 12);
    expect(progress?.finished, isFalse);
    progressPause.release();
    await saving;
    client.corePauseFor = null;
    await tester.pumpAndSettle();
    expect(find.text('课表刷新失败，请重试'), findsNothing);
    final savedShell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(
      savedShell.details.scheduleAccess.imports['selected']?.status,
      ScheduleImportStatus.saved,
    );
    client.importedScheduleRequests.clear();
    await tester.tap(find.byTooltip('刷新').hitTestable().first);
    await tester.pumpAndSettle();
    expect(client.importedScheduleRequests, ['selected']);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
