import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('窄屏大字下课表后台同步与整学期刷新保留当前查询', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = ResourceStore();
    addTearDown(store.dispose);
    final now = DateTime.now();
    store.scheduleTerms.seed(
      const ReadResult<List<Term>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          Term(
            itemCode: 'selected',
            itemName: '本学期',
            selected: true,
            itemIndex: 0,
          ),
        ],
      ),
      updatedAt: now,
    );
    const weeks = ReadResult<List<Week>>(
      resolvedRoute: ConnectionMode.direct,
      data: [
        Week(
          term: 'selected',
          serialNumber: 3,
          name: '第3周',
          curWeek: true,
          startDate: '2026-09-21',
          endDate: '2026-09-27',
        ),
      ],
    );
    store.scheduleWeeks.seed(weeks, updatedAt: now);
    store
        .dynamicSlot<ReadResult<List<Week>>>(const ScheduleWeeksKey('selected'))
        .seed(weeks, updatedAt: now);
    store
        .dynamicSlot<ReadResult<WeeklySchedule>>(
          const ScheduleWeekKey(term: 'selected', week: 3),
        )
        .seed(
          const ReadResult<WeeklySchedule>(
            resolvedRoute: ConnectionMode.direct,
            data: WeeklySchedule(
              arrangedList: [],
              code: '3',
              name: '第3周',
              sectionTimes: [],
            ),
          ),
          updatedAt: now,
        );
    ScheduleImportState? state;
    late StateSetter update;
    final starts = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(1.3)),
              child: ShellFixture(
                user: const UserSummary(username: 'fixture'),
                store: store,
                initialDestination: UiDestination.study,
                onLoadScheduleWeeks: (_, _) async => weeks,
                scheduleImports: {if (state != null) 'selected': state!},
                onSaveScheduleImport: (term) async {
                  starts.add(term);
                },
              ).build(),
            );
          },
        ),
      ),
    );
    await openFeature(tester, FeatureId.schedule);
    expect(starts, ['selected']);
    update(
      () => state = const ScheduleImportState(
        status: ScheduleImportStatus.running,
        progress: ScheduleImportProgress(
          term: 'selected',
          completedWeeks: 1,
          totalWeeks: 2,
          finished: false,
          route: ConnectionMode.direct,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('第3周'), findsOneWidget);
    expect(starts, ['selected']);
    update(
      () => state = const ScheduleImportState(
        status: ScheduleImportStatus.failed,
        progress: ScheduleImportProgress(
          term: 'selected',
          completedWeeks: 2,
          totalWeeks: 2,
          finished: true,
          route: ConnectionMode.direct,
          saveFailure: CacheMaintenanceFailure.capacity,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('空间不足'), findsOneWidget);
    await tester.tap(find.text('重试'));
    expect(starts.length, 2);
    update(
      () => state = const ScheduleImportState(
        status: ScheduleImportStatus.saved,
        progress: ScheduleImportProgress(
          term: 'selected',
          completedWeeks: 2,
          totalWeeks: 2,
          finished: true,
          route: ConnectionMode.direct,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(starts, ['selected', 'selected', 'selected']);
    expect(find.text('第3周'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
