import '../../support/home_shell_harness.dart';
import 'package:ubaa_test_support/home_todos.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore;
import 'package:ubaa_test_support/navigation.dart';

void main() {
  testWidgets('缓存待办恢复不生成失败重试入口，来源失败后保留内容并可重试', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester, date: '2026-09-21', empty: true);
    expect(find.text('缓存博雅待办'), findsOneWidget);
    expect(find.text('缓存研讨室待办'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);
    await mount(tester, date: '2026-09-21', empty: true, failSupplement: true);
    expect(find.text('缓存博雅待办'), findsOneWidget);
    expect(find.text('部分更新失败'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-source-warning')), findsNothing);
  });
  testWidgets('存储空间不足在首页及作业页独立提示且保留在线内容', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(
      tester,
      date: '2026-09-21',
      cacheFailureKind: CacheMaintenanceFailure.capacity,
    );
    expect(find.textContaining('手机存储空间不足'), findsOneWidget);
    expect(find.textContaining('希冀：刷新失败'), findsNothing);
    await openFeature(tester, FeatureId.judge);
    expect(find.textContaining('手机存储空间不足'), findsOneWidget);
    expect(find.text('合成在线作业'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('非空间原因的保存失败不打扰学生且保留在线内容', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(
      tester,
      date: '2026-09-21',
      cacheFailureKind: CacheMaintenanceFailure.corrupt,
    );
    expect(find.textContaining('未能保存'), findsNothing);
    await openFeature(tester, FeatureId.judge);
    expect(find.textContaining('未能保存'), findsNothing);
    expect(find.text('合成在线作业'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('首页部分在线来源不能标成刷新失败和上次结果', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await mount(tester, date: '2026-09-21', partial: true);
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);
    expect(find.textContaining('希冀：刷新失败'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('跨校园午夜后不把昨日缓存课程放在今日下', (tester) async {
    await mount(tester, date: '2026-09-20');
    expect(find.text('昨日合成课程'), findsNothing);
    expect(
      find.byKey(const ValueKey('home-schedule-skeleton')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox());
  });
}

Future<void> mount(
  WidgetTester tester, {
  required String date,
  bool empty = false,
  bool partial = false,
  bool failSupplement = false,
  CacheMaintenanceFailure? cacheFailureKind,
}) async {
  final cacheFailure = cacheFailureKind != null;
  final store = ResourceStore();
  addTearDown(store.dispose);
  store.cgyyOrders.seed(
    ReadResult<CgyyOrdersPage>(
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime.utc(2026, 9, 20, 15),
        complete: true,
        savedForOffline: true,
      ),
      data: const CgyyOrdersPage(
        complete: true,
        content: <CgyyOrder>[
          CgyyOrder(
            id: 9,
            venueName: '缓存研讨室待办',
            reservationStartDate: '2026-09-21 09:00:00',
            reservationEndDate: '2026-09-21 10:00:00',
            orderStatus: 1,
            checkStatus: 1,
            cancelEligibility: ActionEligibility.unknown,
          ),
        ],
        totalElements: 1,
        totalPages: 1,
        size: 20,
        number: 0,
      ),
    ),
    updatedAt: DateTime.utc(2026, 9, 20, 15),
    stale: true,
  );
  store.bykcChosen.seed(
    ReadResult<List<BykcChosenCourse>>(
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime.utc(2026, 9, 20, 15),
        complete: true,
        savedForOffline: true,
      ),
      data: const <BykcChosenCourse>[
        BykcChosenCourse(
          id: 1,
          courseId: 42,
          courseName: '缓存博雅待办',
          courseStartDate: '2026-09-21 08:00:00',
          courseEndDate: '2026-09-21 10:00:00',
          signEligibility: ActionEligibility.unknown,
          signOutEligibility: ActionEligibility.unknown,
          deselectEligibility: ActionEligibility.unknown,
        ),
      ],
    ),
    updatedAt: DateTime.utc(2026, 9, 20, 15),
    stale: true,
  );
  store.judgeSummaries.seed(
    partial || cacheFailure
        ? ReadResult<List<JudgeAssignmentSummary>>(
            resolvedRoute: ConnectionMode.direct,
            data: cacheFailure
                ? const <JudgeAssignmentSummary>[
                    JudgeAssignmentSummary(
                      courseId: 'c',
                      courseName: '合成课程',
                      assignmentId: 'a',
                      title: '合成在线作业',
                      submissionStatus: JudgeSubmissionStatus.unsubmitted,
                      submissionStatusText: '未提交',
                      totalProblems: 1,
                      submittedCount: 0,
                    ),
                  ]
                : const <JudgeAssignmentSummary>[],
            evidence: DataEvidence(
              accountId: 'synthetic',
              origin: DataOrigin.online,
              fetchedAt: DateTime.utc(2026, 9, 20, 15),
              complete: cacheFailure,
              savedForOffline: !cacheFailure,
              cacheFailure: cacheFailureKind,
            ),
          )
        : ReadResult<List<JudgeAssignmentSummary>>(
            resolvedRoute: ConnectionMode.direct,
            data: const <JudgeAssignmentSummary>[],
            evidence: DataEvidence(
              accountId: 'synthetic',
              origin: DataOrigin.persisted,
              fetchedAt: DateTime.utc(2026, 9, 20, 15),
              complete: true,
              savedForOffline: true,
            ),
          ),
    updatedAt: DateTime.utc(2026, 9, 20, 15),
    stale: !cacheFailure,
  );
  await withClock(Clock.fixed(DateTime.utc(2026, 9, 20, 16, 5)), () async {
    await tester.pumpWidget(
      MaterialApp(
        home: HomeShellHarness(
          project: homeTodoFixture,
          loadSupplement: failSupplement
              ? (_, __) async => FeatureResult.failure(
                  const UiError(
                    code: UbaaErrorCode.networkError,
                    title: '网络不可用',
                    message: '合成失败',
                  ),
                )
              : null,
          fixture: ShellFixture(
            homeClock: clock,
            store: store,
            snapshots: {
              for (final id in FeatureId.values)
                id: FeatureSnapshot(feature: id),
              FeatureId.judge: partial || cacheFailure
                  ? FeatureSnapshot(
                      feature: FeatureId.judge,
                      status: cacheFailure
                          ? FeatureLoadStatus.success
                          : FeatureLoadStatus.stale,
                      evidence: DataEvidence(
                        accountId: 'synthetic',
                        origin: DataOrigin.online,
                        fetchedAt: DateTime.utc(2026, 9, 20, 15),
                        complete: cacheFailure,
                        savedForOffline: !cacheFailure,
                        cacheFailure: cacheFailureKind,
                      ),
                    )
                  : CachedFeatureProjection(
                      feature: FeatureId.judge,
                      accountId: 'synthetic',
                      route: ConnectionMode.direct,
                      fetchedAt: DateTime.utc(2026, 9, 20, 15),
                      complete: true,
                    ).toSnapshot(),
              FeatureId.schedule: CachedFeatureProjection(
                feature: FeatureId.schedule,
                accountId: 'synthetic',
                route: ConnectionMode.direct,
                fetchedAt: DateTime.utc(2026, 9, 20, 15),
                complete: true,
                scopeDate: date,
                details: empty
                    ? []
                    : const [
                        FeatureDetail(
                          title: '昨日合成课程',
                          presentation: TodayCoursePresentation(
                            time: '08:00',
                            place: '合成教室',
                          ),
                        ),
                      ],
              ).toSnapshot(),
            },
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  });
}
