import 'package:ubaa_ui/src/features/home/shell_helpers.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/shared/sync_status.dart';
import '../../support/home_shell_harness.dart';

void main() {
  test('完整混合来源不提示异常，渐进读取先展示进度', () {
    HomeState home(bool refining, bool complete, {bool offline = false}) =>
        HomeState(
          offline: offline,
          now: DateTime(2026),
          sources: {
            FeatureId.judge: FeatureSnapshot(
              feature: FeatureId.judge,
              status: refining
                  ? FeatureLoadStatus.loading
                  : FeatureLoadStatus.success,
              refining: refining,
              evidence: DataEvidence(
                accountId: 'synthetic',
                origin: DataOrigin.mixed,
                fetchedAt: DateTime(2026),
                complete: complete,
                savedForOffline: true,
              ),
            ),
          },
          schedule: const HomeScheduleState(
            date: '2026-01-01',
            snapshot: FeatureSnapshot(feature: FeatureId.schedule),
          ),
        );
    expect(homeSyncNotice(home(false, true)), isNull);
    expect(homeSyncNotice(home(true, false, offline: true)), '离线，显示已保存数据');
    expect(homeSyncNotice(home(true, false)), isNull);
    expect(homeSyncNotice(home(false, false)), isNull);
  });

  testWidgets('首页希冀作业渐进更新时在待办区显示滚动条，顶栏不显示文字提示也不转圈', (tester) async {
    final now = DateTime(2026, 11, 14, 9);
    final homeState = HomeState(
      now: now,
      busy: true,
      refining: true,
      projected: true,
      sources: {
        FeatureId.judge: const FeatureSnapshot(
          feature: FeatureId.judge,
          status: FeatureLoadStatus.loading,
          refining: true,
        ),
      },
      schedule: const HomeScheduleState(
        date: '2026-11-14',
        remote: true,
        snapshot: FeatureSnapshot(
          feature: FeatureId.schedule,
          status: FeatureLoadStatus.empty,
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
        home: ShellFixture(
          user: null,
          snapshots: homeState.sources,
          homeState: homeState,
        ).build(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('正在更新希冀作业'), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-refining')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-todos-refining')),
        matching: find.byType(LinearProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(find.text('更新中'), findsNothing);
  });

  testWidgets('首页希冀作业渐进更新时滚动条不导致待办列表上下跳动', (tester) async {
    final now = DateTime(2026, 11, 14, 9);
    Future<void> mountRefining(bool refining) async {
      final homeState = HomeState(
        now: now,
        busy: refining,
        refining: refining,
        projected: true,
        sources: {
          FeatureId.judge: FeatureSnapshot(
            feature: FeatureId.judge,
            status: refining
                ? FeatureLoadStatus.loading
                : FeatureLoadStatus.success,
            refining: refining,
          ),
        },
        schedule: const HomeScheduleState(
          date: '2026-11-14',
          remote: true,
          snapshot: FeatureSnapshot(
            feature: FeatureId.schedule,
            status: FeatureLoadStatus.empty,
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
          home: ShellFixture(
            user: null,
            snapshots: homeState.sources,
            homeState: homeState,
          ).build(),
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
      final sources = {
        FeatureId.exam: FeatureSnapshot(
          feature: FeatureId.exam,
          status: failed
              ? FeatureLoadStatus.failure
              : abandoned
              ? FeatureLoadStatus.stale
              : FeatureLoadStatus.empty,
          evidence: abandoned
              ? DataEvidence(
                  accountId: 'synthetic',
                  origin: DataOrigin.online,
                  fetchedAt: old,
                  complete: true,
                  savedForOffline: false,
                )
              : null,
          error: failed
              ? const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '连接失败',
                  message: '合成网络错误',
                )
              : null,
          updatedAt: now,
        ),
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: ShellFixture(
            user: null,
            onRetryHomeSource: (feature) async => retries.add(feature),
            snapshots: sources,
            homeActivity: activity,
            homeState: HomeState(
              now: now,
              sources: sources,
              schedule: const HomeScheduleState(
                date: '2026-11-14',
                remote: true,
                snapshot: FeatureSnapshot(feature: FeatureId.schedule),
              ),
              week: incomplete
                  ? FeatureResult.success(
                      evidence: DataEvidence(
                        accountId: 'synthetic',
                        origin: DataOrigin.online,
                        fetchedAt: now,
                        complete: false,
                        savedForOffline: false,
                      ),
                    )
                  : cache
                  ? FeatureResult.success(evidence: cached)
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
    await withClock(Clock.fixed(now), () async {
      await mount(cache: true);
      expect(statusText('部分数据使用缓存'), findsNothing);
      await mount(cache: true, failed: true);
      expect(statusText('部分更新失败'), findsOneWidget);
      await tester.tap(statusText('部分更新失败'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('${FeatureId.exam.title}：更新失败：连接失败'), findsOneWidget);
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
      expect(find.text('${FeatureId.exam.title}：显示上次数据'), findsOneWidget);
      expect(find.text('${FeatureId.schedule.title}：尚未更新'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await mount(cache: true, failed: true, busy: true);
      expect(statusText('更新中'), findsOneWidget);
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
    FeatureSnapshot online(
      FeatureId feature,
      FeatureLoadStatus status,
      DateTime fetchedAt, {
      bool complete = true,
    }) => FeatureSnapshot(
      feature: feature,
      status: status,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.online,
        fetchedAt: fetchedAt,
        complete: complete,
        savedForOffline: false,
      ),
    );
    final sources = {
      FeatureId.ygdk: online(
        FeatureId.ygdk,
        FeatureLoadStatus.stale,
        now,
        complete: false,
      ),
      FeatureId.exam: online(
        FeatureId.exam,
        FeatureLoadStatus.stale,
        now.subtract(const Duration(days: 1)),
      ),
    };
    await withClock(Clock.fixed(now), () async {
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            user: null,
            snapshots: sources,
            homeState: HomeState(
              now: now,
              sources: sources,
              schedule: HomeScheduleState(
                date: '2026-11-14',
                snapshot: online(
                  FeatureId.schedule,
                  FeatureLoadStatus.success,
                  now,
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
      expect(find.text('${FeatureId.exam.title}：显示上次数据'), findsOneWidget);
      expect(find.text('${FeatureId.schedule.title}：更新完成'), findsOneWidget);
      expect(find.text('${FeatureId.ygdk.title}：部分数据未更新完整'), findsOneWidget);
    });
  });

  testWidgets('首页来源已包含课表时更新详情不重复列出课表', (tester) async {
    final now = DateTime.utc(2026, 11, 14, 12);
    FeatureSnapshot online(FeatureId feature, FeatureLoadStatus status) =>
        FeatureSnapshot(
          feature: feature,
          status: status,
          evidence: DataEvidence(
            accountId: 'test',
            origin: DataOrigin.online,
            fetchedAt: now,
            complete: true,
            savedForOffline: false,
          ),
        );
    final sources = <FeatureId, FeatureSnapshot>{
      FeatureId.schedule: online(FeatureId.schedule, FeatureLoadStatus.success),
      FeatureId.exam: online(FeatureId.exam, FeatureLoadStatus.stale),
    };
    await withClock(Clock.fixed(now), () async {
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            user: null,
            snapshots: sources,
            homeState: HomeState(
              now: now,
              sources: sources,
              schedule: HomeScheduleState(
                date: '2026-11-14',
                snapshot: online(FeatureId.schedule, FeatureLoadStatus.success),
              ),
              updatedAt: now,
              projected: true,
            ),
          ).build(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('部分数据使用缓存'), findsNothing);
      await tester.tap(find.text('更新于 ${uiFormatSyncTime(now, now: now)}'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('${FeatureId.schedule.title}：更新完成'), findsOneWidget);
      expect(find.text('${FeatureId.exam.title}：显示上次数据'), findsOneWidget);
    });
  });
}
