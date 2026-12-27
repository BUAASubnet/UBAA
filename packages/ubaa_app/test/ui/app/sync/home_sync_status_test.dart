import 'package:ubaa_app/src/ui/common/tag.dart' show UiTag;
import 'package:ubaa_app/src/ui/features/home/shell_helpers.dart';
import 'package:ubaa_app/src/ui/shared/dialogs/sheet.dart' show UiSheetBody;
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart';
import '../../support/home_shell_harness.dart';

void main() {
  test('完整混合来源不提示异常，渐进读取先展示进度', () {
    HomeState home(bool refining, bool complete, {bool offline = false}) =>
        HomeState(
          offline: offline,
          now: DateTime(2026),
          judgeSummaries: SlotState<ReadResult<List<JudgeAssignmentSummary>>>(
            data: ReadResult<List<JudgeAssignmentSummary>>(
              data: const [],
              evidence: DataEvidence(
                accountId: 'synthetic',
                origin: DataOrigin.mixed,
                fetchedAt: DateTime(2026),
                complete: complete,
                savedForOffline: true,
              ),
            ),
            activity: refining
                ? SyncActivity.silentRevalidating
                : SyncActivity.idle,
          ),
          schedule: const HomeScheduleState(
            date: '2026-01-01',
            slot: SlotState<ReadResult<BridgeTodaySchedule>>(),
          ),
        );
    expect(homeSyncNotice(home(false, true)), isNull);
    expect(homeSyncNotice(home(true, false, offline: true)), '离线，显示已保存数据');
    expect(homeSyncNotice(home(true, false)), isNull);
    expect(homeSyncNotice(home(false, false)), isNull);
  });

  testWidgets('首页希冀作业渐进更新时滚动条不导致待办列表上下跳动', (tester) async {
    final now = DateTime(2026, 11, 14, 9);
    Future<void> mountRefining(bool refining) async {
      final homeState = HomeState(
        now: now,
        busy: refining,
        refining: refining,
        projected: true,
        judgeSummaries: SlotState<ReadResult<List<JudgeAssignmentSummary>>>(
          data: const ReadResult<List<JudgeAssignmentSummary>>(data: []),
          activity: refining
              ? SyncActivity.silentRevalidating
              : SyncActivity.idle,
        ),
        schedule: const HomeScheduleState(
          date: '2026-11-14',
          remote: true,
          slot: SlotState<ReadResult<BridgeTodaySchedule>>(
            data: ReadResult<BridgeTodaySchedule>(
              data: BridgeTodaySchedule(classes: [], date: '2026-11-14'),
            ),
          ),
        ),
        todos: [
          HomeTodo(
            id: 't1',
            feature: FeatureId.spoc,
            title: '已有待办',
            subtitle: '课程甲',
            statusLabel: '未提交',
            timeLabel: '明天',
            sortTime: now.add(const Duration(days: 1)),
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(user: null, homeState: homeState).build(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }

    await mountRefining(false);
    final beforeTop = tester
        .getRect(find.byKey(const ValueKey('home-todos')))
        .top;

    await mountRefining(true);
    final refiningBar = find.byKey(const ValueKey('home-todos-refining'));
    expect(refiningBar, findsOneWidget);
    expect(tester.getSize(refiningBar).height, lessThanOrEqualTo(4.5));
    expect(
      tester.getRect(find.byKey(const ValueKey('home-todos'))).top,
      beforeTop,
    );
    expect(find.text('正在更新希冀作业'), findsNothing);
    expect(find.text('更新中'), findsNothing);

    await mountRefining(false);
    expect(refiningBar, findsNothing);
    expect(
      tester.getRect(find.byKey(const ValueKey('home-todos'))).top,
      beforeTop,
    );
  });
  testWidgets('首页分别显示缓存、失败和恢复状态，刷新期间显示更新中', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final now = DateTime(2026, 11, 14, 9);
    final retries = <FeatureId>[];
    final old = now.subtract(const Duration(days: 1));
    final cached = DataEvidence(
      accountId: 'synthetic',
      origin: DataOrigin.persisted,
      fetchedAt: old,
      complete: true,
      savedForOffline: true,
    );
    final activity = ValueNotifier<SyncActivity>(SyncActivity.idle);
    addTearDown(activity.dispose);
    Future<void> mount({
      bool cache = false,
      bool failed = false,
      bool busy = false,
      bool incomplete = false,
      bool abandoned = false,
    }) async {
      activity.value = busy ? SyncActivity.userRefreshing : SyncActivity.idle;
      final examSlot = SlotState<ReadResult<ExamArrangement>>(
        data: failed
            ? null
            : ReadResult<ExamArrangement>(
                data: const ExamArrangement(arranged: [], notArranged: []),
                evidence: abandoned
                    ? DataEvidence(
                        accountId: 'synthetic',
                        origin: DataOrigin.online,
                        fetchedAt: old,
                        complete: true,
                        savedForOffline: false,
                      )
                    : null,
              ),
        stale: abandoned,
        issue: failed
            ? const UiError(
                code: UbaaErrorCode.networkError,
                title: '连接失败',
                message: '合成网络错误',
              )
            : null,
        updatedAt: now,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: ShellFixture(
            user: null,
            onRetryHomeSource: (feature) async => retries.add(feature),
            homeActivity: activity,
            homeState: HomeState(
              now: now,
              exams: examSlot,
              schedule: const HomeScheduleState(
                date: '2026-11-14',
                remote: true,
                slot: SlotState<ReadResult<BridgeTodaySchedule>>(),
              ),
              scheduleWeeks: incomplete
                  ? SlotState<ReadResult<List<Week>>>(
                      data: ReadResult<List<Week>>(
                        data: const [],
                        evidence: DataEvidence(
                          accountId: 'synthetic',
                          origin: DataOrigin.online,
                          fetchedAt: now,
                          complete: false,
                          savedForOffline: false,
                        ),
                      ),
                    )
                  : cache
                  ? SlotState<ReadResult<List<Week>>>(
                      data: ReadResult<List<Week>>(
                        data: const [],
                        evidence: cached,
                      ),
                    )
                  : null,
              updatedAt: now,
              busy: busy,
              projected: true,
            ),
          ).build(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }

    Finder statusText(String value) => find.descendant(
      of: find.byType(UiSyncStatus),
      matching: find.text(value),
    );
    void expectSyncDetail(FeatureId feature, String status) {
      final title = find.descendant(
        of: find.byType(UiSheetBody),
        matching: find.text(feature.title),
      );
      final row = find.ancestor(of: title, matching: find.byType(Row)).first;
      expect(
        find.descendant(of: row, matching: find.widgetWithText(UiTag, status)),
        findsOneWidget,
      );
    }

    await withClock(Clock.fixed(now), () async {
      await mount(cache: true);
      expect(statusText('部分数据使用缓存'), findsNothing);
      await mount(cache: true, failed: true);
      expect(statusText('部分更新失败'), findsOneWidget);
      await tester.tap(statusText('部分更新失败'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expectSyncDetail(FeatureId.exam, '更新失败：连接失败');
      await tester.tap(find.text('重新获取'));
      expect(retries, [FeatureId.exam]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await mount(abandoned: true);
      final staleLabel = '更新于 ${uiFormatSyncTime(old, now: now)}';
      expect(statusText('部分数据使用缓存'), findsNothing);
      await tester.tap(statusText(staleLabel));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expectSyncDetail(FeatureId.exam, '显示上次数据');
      expectSyncDetail(FeatureId.schedule, '尚未更新');
      await tester.tap(find.text('关闭'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await mount(cache: true, failed: true, busy: true);
      await tester.pump();
      expect(find.byKey(const ValueKey('shell-sync-progress')), findsOneWidget);
      expect(statusText('更新中'), findsNothing);
      await mount(incomplete: true);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(statusText('部分数据未更新完整'), findsNothing);
      await mount();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
      expect(
        find.descendant(
          of: find.byType(UiSyncStatus),
          matching: find.byType(Text),
        ),
        findsNothing,
      );
    });
  });

  testWidgets('首页来源详情区分本次部分更新、过期数据和完整在线更新', (tester) async {
    final now = DateTime(2026, 11, 14, 9);
    DataEvidence onlineEvidence(DateTime fetchedAt, {bool complete = true}) =>
        DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.online,
          fetchedAt: fetchedAt,
          complete: complete,
          savedForOffline: false,
        );
    await withClock(Clock.fixed(now), () async {
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            user: null,
            homeState: HomeState(
              now: now,
              ygdk: SlotState<ReadResult<YgdkOverview>>(
                data: ReadResult<YgdkOverview>(
                  data: const YgdkOverview(
                    complete: false,
                    retainedCounts: false,
                    summary: YgdkTermSummary(
                      termCount: 0,
                      termCountUnobserved: false,
                      weekCount: 0,
                    ),
                    classifyId: 1,
                    classifyName: '',
                    defaultItemId: 1,
                    defaultItemName: '',
                    items: [],
                  ),
                  evidence: onlineEvidence(now, complete: false),
                ),
                stale: true,
              ),
              exams: SlotState<ReadResult<ExamArrangement>>(
                data: ReadResult<ExamArrangement>(
                  data: const ExamArrangement(arranged: [], notArranged: []),
                  evidence: onlineEvidence(
                    now.subtract(const Duration(days: 1)),
                  ),
                ),
                stale: true,
              ),
              schedule: HomeScheduleState(
                date: '2026-11-14',
                slot: SlotState<ReadResult<BridgeTodaySchedule>>(
                  data: ReadResult<BridgeTodaySchedule>(
                    data: const BridgeTodaySchedule(
                      classes: [],
                      date: '2026-11-14',
                    ),
                    evidence: onlineEvidence(now),
                  ),
                ),
              ),
              updatedAt: now,
              projected: true,
            ),
          ).build(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('部分数据未更新完整'), findsNothing);
      await tester.tap(
        find.text(
          '更新于 ${uiFormatSyncTime(now.subtract(const Duration(days: 1)), now: now)}',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      void expectSyncDetail(FeatureId feature, String status) {
        final title = find.descendant(
          of: find.byType(UiSheetBody),
          matching: find.text(feature.title),
        );
        final row = find.ancestor(of: title, matching: find.byType(Row)).first;
        expect(
          find.descendant(
            of: row,
            matching: find.widgetWithText(UiTag, status),
          ),
          findsOneWidget,
        );
      }

      expectSyncDetail(FeatureId.exam, '显示上次数据');
      expectSyncDetail(FeatureId.schedule, '更新完成');
      expectSyncDetail(FeatureId.ygdk, '部分数据未更新完整');
    });
  });
}
