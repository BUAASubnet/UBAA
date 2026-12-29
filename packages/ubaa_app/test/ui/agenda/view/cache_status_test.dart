import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/ui.dart';
import '../../support/home_shell_harness.dart';
import '../flow_test.dart' show opened;
import '../support.dart';
import '../data_sheet_support.dart';

void main() {
  testWidgets('学校刷新期间面板保持打开，完成后显示新时间，导入课表调用专用操作', (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = MemoryAgenda();
    AgendaSource source(DateTime updated) {
      final epoch = updated.millisecondsSinceEpoch ~/ 1000;
      return AgendaSource(
        feature: AgendaFeature.exam,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.exams,
            ),
            fetchedAt: epoch,
            lastVerifiedAt: epoch,
            lastAttemptAt: epoch,
            lastAttemptSucceeded: true,
            completeness: AgendaCompleteness.complete,
          ),
        ],
        missingScopes: [],
        unprojectableCount: 0,
      );
    }

    backend.sources.add(source(DateTime.utc(2026, 11, 5)));
    final service = await opened(backend);
    final refreshDone = Completer<void>();
    var refreshed = 0, imported = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 1,
            route: ConnectionMode.direct,
            term: 'synthetic',
            onOpenSchool: (_) => fail('已有专用操作时不应回退到学校页面'),
            display: AgendaDisplayOptions(now: DateTime.utc(2026, 11, 5, 9)),
            school: AgendaSchoolOptions(
              onRefreshSchool: () async {
                refreshed++;
                await refreshDone.future;
                backend.sources
                  ..clear()
                  ..add(source(DateTime.utc(2026, 11, 5, 1)));
                await backend.create(
                  AgendaDraft(
                    content: AgendaContent(
                      kind: AgendaKind.task,
                      title: '刷新后读取的事项',
                      allDay: false,
                    ),
                    exdates: [],
                  ),
                  AgendaTime(
                    rfc3339: '2026-11-05T09:00:00+08:00',
                    timezone: 'Asia/Shanghai',
                  ),
                );
              },
              onImportSchedule: () => imported++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openAgendaDataSheet(tester);
    expect(find.text('数据与同步').hitTestable(), findsOneWidget);
    final sheetRoute = ModalRoute.of(tester.element(find.text('数据与同步')))!;
    final exam = find.byKey(const ValueKey('agenda-cache-exam'));
    expect(
      find.descendant(of: exam, matching: find.text('1 小时前更新')),
      findsOneWidget,
    );
    final refresh = find.widgetWithText(FilledButton, '刷新学校日程');
    await tester.ensureVisible(refresh);
    await tester.tap(refresh);
    await tester.pump();
    await tester.pump();
    expect(refreshed, 1);
    final refreshing = find.widgetWithText(FilledButton, '正在刷新');
    expect(tester.widget<FilledButton>(refreshing).onPressed, isNull);
    expect(
      find.descendant(
        of: refreshing,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(sheetRoute.isCurrent, isTrue);
    expect(ModalRoute.of(tester.element(find.text('数据与同步'))), same(sheetRoute));

    refreshDone.complete();
    await tester.pumpAndSettle();
    expect(sheetRoute.isCurrent, isTrue);
    expect(ModalRoute.of(tester.element(find.text('数据与同步'))), same(sheetRoute));
    expect(
      find.descendant(of: exam, matching: find.text('刚刚更新')),
      findsOneWidget,
    );
    expect(tester.widget<FilledButton>(refresh).onPressed, isNotNull);
    await closeAgendaDataSheet(tester);
    expect(find.text('刷新后读取的事项').hitTestable(), findsOneWidget);
    expect(
      ModalRoute.of(tester.element(find.byType(AgendaView)))!.isCurrent,
      isTrue,
    );
    await openAgendaDataSheet(tester);
    await tester.tap(find.widgetWithText(OutlinedButton, '刷新课表'));
    await tester.pumpAndSettle();
    expect(imported, 1);
    expect(refreshed, 1);
    expect(
      ModalRoute.of(tester.element(find.byType(AgendaView)))!.isCurrent,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await service.dispose();
  });

  testWidgets('学校来源分别展示最近更新时间和更新失败', (tester) async {
    final backend = MemoryAgenda();
    int epoch(int day, int hour) =>
        DateTime.utc(2026, 11, day, hour).millisecondsSinceEpoch ~/ 1000;
    backend.sources.addAll([
      AgendaSource(
        feature: AgendaFeature.schedule,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.scheduleWeek,
              week: 9,
            ),
            fetchedAt: epoch(5, 1),
            lastVerifiedAt: epoch(5, 2),
            lastAttemptAt: epoch(5, 2),
            lastAttemptSucceeded: true,
            completeness: AgendaCompleteness.complete,
          ),
        ],
        missingScopes: [],
        semesterImported: true,
        unprojectableCount: 0,
      ),
      AgendaSource(
        feature: AgendaFeature.exam,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.exams,
            ),
            fetchedAt: epoch(1, 1),
            lastVerifiedAt: epoch(2, 1),
            lastAttemptAt: epoch(5, 3),
            lastAttemptSucceeded: false,
            completeness: AgendaCompleteness.partial,
          ),
        ],
        missingScopes: [],
        unprojectableCount: 0,
      ),
    ]);
    final service = await opened(backend);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 1,
            route: ConnectionMode.direct,
            term: 'synthetic',
            display: AgendaDisplayOptions(now: DateTime(2026, 11, 5, 11, 7)),
            onOpenSchool: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openAgendaDataSheet(tester);
    expect(find.text('学校数据'), findsOneWidget);
    expect(find.text('1 小时前更新 · 考试更新失败'), findsOneWidget);
    final exam = find.byKey(const ValueKey('agenda-cache-exam'));
    final schedule = find.byKey(const ValueKey('agenda-cache-schedule'));
    expect(
      find.descendant(of: exam, matching: find.text('考试')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: exam, matching: find.text('更新失败')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: schedule, matching: find.text('课程')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: schedule, matching: find.text('1 小时前更新')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
    await service.dispose();
  });

  testWidgets('外部学校刷新期间打开数据与同步面板显示正在刷新，完成后保持打开并更新状态', (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = MemoryAgenda();
    AgendaSource examSource(DateTime updated, {bool succeeded = true}) {
      final epoch = updated.millisecondsSinceEpoch ~/ 1000;
      return AgendaSource(
        feature: AgendaFeature.exam,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.exams,
            ),
            fetchedAt: epoch,
            lastVerifiedAt: epoch,
            lastAttemptAt: epoch,
            lastAttemptSucceeded: succeeded,
            completeness: succeeded
                ? AgendaCompleteness.complete
                : AgendaCompleteness.partial,
          ),
        ],
        missingScopes: [],
        unprojectableCount: 0,
      );
    }

    backend.sources.add(
      examSource(DateTime.utc(2026, 11, 5), succeeded: false),
    );
    final service = await opened(backend);
    final refreshing = ValueNotifier<bool>(true);
    addTearDown(refreshing.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: refreshing,
            builder: (_, schoolRefreshing, _) => AgendaView(
              service: service,
              scopeKey: 1,
              route: ConnectionMode.direct,
              term: 'synthetic',
              onOpenSchool: (_) {},
              display: AgendaDisplayOptions(now: DateTime.utc(2026, 11, 5, 9)),
              school: AgendaSchoolOptions(
                schoolRefreshing: schoolRefreshing,
                onRefreshSchool: () async {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openBusyDataSheet(tester);

    expect(find.text('数据与同步').hitTestable(), findsOneWidget);
    final sheetRoute = ModalRoute.of(tester.element(find.text('数据与同步')))!;
    final exam = find.byKey(const ValueKey('agenda-cache-exam'));
    expect(
      find.descendant(of: exam, matching: find.text('更新失败')),
      findsOneWidget,
    );
    final busyButton = find.widgetWithText(FilledButton, '正在刷新');
    expect(tester.widget<FilledButton>(busyButton).onPressed, isNull);
    expect(
      find.descendant(
        of: busyButton,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );

    backend.sources
      ..clear()
      ..add(examSource(DateTime.utc(2026, 11, 5, 1)));
    refreshing.value = false;
    await tester.pumpAndSettle();

    expect(sheetRoute.isCurrent, isTrue);
    expect(ModalRoute.of(tester.element(find.text('数据与同步'))), same(sheetRoute));
    expect(
      find.descendant(of: exam, matching: find.text('刚刚更新')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: exam, matching: find.text('更新失败')),
      findsNothing,
    );
    final refresh = find.widgetWithText(FilledButton, '刷新学校日程');
    expect(tester.widget<FilledButton>(refresh).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await service.dispose();
  });

  testWidgets('主壳后台学校刷新进行中打开数据与同步面板，刷新完成后实时更新来源时间', (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = MemoryAgenda();
    AgendaSource examSource(DateTime updated) {
      final epoch = updated.millisecondsSinceEpoch ~/ 1000;
      return AgendaSource(
        feature: AgendaFeature.exam,
        observations: [
          AgendaObservation(
            scope: AgendaCacheScope(
              route: ConnectionMode.direct,
              kind: AgendaCacheKind.exams,
            ),
            fetchedAt: epoch,
            lastVerifiedAt: epoch,
            lastAttemptAt: epoch,
            lastAttemptSucceeded: true,
            completeness: AgendaCompleteness.complete,
          ),
        ],
        missingScopes: [],
        unprojectableCount: 0,
      );
    }

    backend.sources.add(examSource(DateTime.utc(2026, 11, 5)));
    final service = await opened(backend);
    final homeActivity = ValueNotifier<SyncActivity>(
      SyncActivity.silentRevalidating,
    );
    addTearDown(homeActivity.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.agenda,
          cacheAccountId: 'synthetic',
          homeClock: Clock.fixed(DateTime.utc(2026, 11, 5, 1)),
          homeActivity: homeActivity,
          agenda: AgendaAccess(service: service, term: 'synthetic'),
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    await _openBusyDataSheet(tester);

    expect(find.text('数据与同步').hitTestable(), findsOneWidget);
    final sheetRoute = ModalRoute.of(tester.element(find.text('数据与同步')))!;
    final exam = find.byKey(const ValueKey('agenda-cache-exam'));
    expect(
      find.descendant(of: exam, matching: find.text('1 小时前更新')),
      findsOneWidget,
    );
    final busyButton = find.widgetWithText(FilledButton, '正在刷新');
    expect(tester.widget<FilledButton>(busyButton).onPressed, isNull);

    backend.sources
      ..clear()
      ..add(examSource(DateTime.utc(2026, 11, 5, 1)));
    homeActivity.value = SyncActivity.idle;
    await tester.pumpAndSettle();

    expect(sheetRoute.isCurrent, isTrue);
    expect(ModalRoute.of(tester.element(find.text('数据与同步'))), same(sheetRoute));
    expect(
      find.descendant(of: exam, matching: find.text('刚刚更新')),
      findsOneWidget,
    );
    final refresh = find.widgetWithText(FilledButton, '刷新学校日程');
    expect(tester.widget<FilledButton>(refresh).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await service.dispose();
  });
}

Future<void> _openBusyDataSheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多日程操作'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('agenda-data-menu')));
  // 先完成弹窗菜单退场触发 onSelected，再推进底部面板入场动画（刷新中不可 pumpAndSettle）。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}
