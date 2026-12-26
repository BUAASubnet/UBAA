import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/src/ui/features/schedule/page.dart';
import 'package:ubaa_app/ui.dart';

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
    UbaaShellHost host() =>
        tester.widget<UbaaMainShell>(find.byType(UbaaMainShell)).host;
    await expectLater(
      host().saveScheduleImport!('selected'),
      throwsA(isA<UiError>()),
    );
    await tester.pumpAndSettle();
    final state = host().scheduleImports['selected']!;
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
        const ReadResult<List<Term>>(
          data: [
            Term(
              itemCode: 'selected',
              itemName: '合成学期',
              selected: true,
              itemIndex: 0,
            ),
          ],
        );
    const weeksResult = ReadResult<List<Week>>(
      data: [
        Week(
          term: 'selected',
          serialNumber: 3,
          name: '合成第3周',
          curWeek: true,
          startDate: '2026-09-21',
          endDate: '2026-09-27',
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

    final page = tester.widget<SchedulePage>(find.byType(SchedulePage));

    final terms = await page.loadTerms!(true);
    expect(terms.data.single.itemName, '合成学期');
    final weeks = await page.loadWeeks!('selected', true);
    expect(weeks.data.single.name, '合成第3周');
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.importedSchedule) {
        throw const BackendException(UbaaErrorCode.internalError);
      }
      return client.remoteCoreData[id];
    };
    await expectLater(page.onSave!('selected'), throwsA(isA<UiError>()));
    await tester.pumpAndSettle();
    expect(find.text('课表刷新失败，请重试'), findsOneWidget);
    client.onFetchCoreSlot = null;
    client.remoteImportedSchedules['selected'] = const [
      BridgeCourseHubWeek(
        week: Week(
          term: 'selected',
          serialNumber: 3,
          name: '合成第3周',
          curWeek: true,
          startDate: '2026-09-21',
          endDate: '2026-09-27',
        ),
        schedule: WeeklySchedule(
          arrangedList: [],
          code: '3',
          name: '合成第3周',
          sectionTimes: [],
        ),
      ),
    ];
    final failedShell = tester.widget<UbaaMainShell>(
      find.byType(UbaaMainShell),
    );
    final progressPause = AsyncPause();
    client.corePauseFor = (id) =>
        id == CoreSlotId.importedSchedule ? progressPause : null;
    final saving = failedShell.host.saveScheduleImport!('selected');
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
    final progress = importingShell.host.scheduleImports['selected']?.progress;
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
      savedShell.host.scheduleImports['selected']?.status,
      ScheduleImportStatus.saved,
    );
    client.importedScheduleRequests.clear();
    await tester.tap(find.byTooltip('刷新').hitTestable().first);
    await tester.pumpAndSettle();
    expect(client.importedScheduleRequests, ['selected']);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
