import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('新账号失效水位不能证明首页待办已经完整读取', () {
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    store.seedFromBootstrap(
      sampleBootstrapData(mutationSeq: 1, homeTodos: const []),
    );
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.waiting);
    expect(store.homeTodos.value.hasData, isFalse);
  });

  test('写后刷新打断在途强刷且仅在新结果到达后结束加载', () async {
    final slot = ResourceSlot<String>(
      staleTime: Duration.zero,
      backing: ResourceBacking.memoryOnly,
    );
    addTearDown(slot.dispose);
    final activities = <SyncActivity>[];
    slot.addListener(() => activities.add(slot.value.activity));
    final first = Completer<String>();
    final second = Completer<String>();
    RequestCancellation? oldCancellation;
    final oldLoad = slot.load(
      fetcher: (cancel) {
        oldCancellation = cancel;
        return first.future;
      },
      userInitiated: true,
      forceRefresh: true,
      now: DateTime.now,
    );
    final newLoad = slot.load(
      fetcher: (_) => second.future,
      userInitiated: false,
      forceRefresh: true,
      supersedeInFlight: true,
      now: DateTime.now,
    );
    expect(oldCancellation?.isCancelled, isTrue);
    first.complete('写前');
    await oldLoad;
    expect(slot.value.data, isNull);
    expect(activities, isNot(contains(SyncActivity.idle)));
    second.complete('写后');
    await newLoad;
    expect(slot.value.data, '写后');
    expect(activities.where((a) => a == SyncActivity.idle), hasLength(1));
  });

  test('SWR staleTime 策略：3-5 分钟内前台切回跳过重复刷新，超期仅重验可见槽位，手动强制刷新穿透', () async {
    var clock = DateTime.utc(2026, 9, 21, 8, 0);
    final client = FakeBridgeSessionClient();
    client.remoteCoreData[CoreSlotId.scheduleToday] =
        const FeatureResult.success(
          summary: '1门课程',
          details: <FeatureDetail>[FeatureDetail(title: '编译原理')],
        );
    client.remoteCoreData[CoreSlotId.exams] = const FeatureResult.success(
      summary: '1场考试',
      details: <FeatureDetail>[FeatureDetail(title: '操作系统期末')],
    );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);

    void noop() {}
    store.scheduleToday.addListener(noop);
    store.exams.addListener(noop);
    // grades 无监听者（不可见）
    store.grades.seed(
      const FeatureResult.empty(),
      updatedAt: clock.subtract(const Duration(hours: 2)),
      stale: false,
    );

    // 首次拉取 scheduleToday 与 exams
    await store.refreshCoreSlot(CoreSlotId.scheduleToday);
    await store.refreshCoreSlot(CoreSlotId.exams);
    expect(client.fetchedCoreSlots, [
      CoreSlotId.scheduleToday,
      CoreSlotId.exams,
    ]);
    expect(store.scheduleToday.value.data?.details.single.title, '编译原理');
    expect(store.scheduleToday.value.showsSpinner, isFalse);

    // 2 分钟后前台恢复：scheduleToday(4m) 和 exams(30m) 均未过期，全部跳过
    clock = clock.add(const Duration(minutes: 2));
    client.fetchedCoreSlots.clear();
    await store.revalidateStaleVisible();
    expect(client.fetchedCoreSlots, isEmpty);

    // 再过 3 分钟（累计 5 分钟 > 4m）：只有 scheduleToday 超期且可见，exams(30m) 和不可见的 grades 不刷新
    clock = clock.add(const Duration(minutes: 3));
    await store.revalidateStaleVisible();
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleToday]);

    // 刚刷完 scheduleToday，手动下拉刷新应穿透 staleTime 强制拉取并进入 userRefreshing 态
    client.fetchedCoreSlots.clear();
    final pause = AsyncPause();
    client.corePauseFor = (id) => id == CoreSlotId.scheduleToday ? pause : null;
    final manual = store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      userInitiated: true,
      forceRefresh: true,
    );
    await pause.reached;
    expect(store.scheduleToday.value.activity, SyncActivity.userRefreshing);
    expect(store.scheduleToday.value.showsSpinner, isTrue);
    expect(store.scheduleToday.value.isInitialLoading, isFalse);
    expect(store.scheduleToday.value.hasData, isTrue);
    pause.release();
    await manual;
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleToday]);
    expect(store.scheduleToday.value.activity, SyncActivity.idle);

    store.scheduleToday.removeListener(noop);
    store.exams.removeListener(noop);
  });

  test('checkMutationSeq 发现 CLI 写入推进水位后立即重读受影响的 SqliteBacked 槽位', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient()..mutationSeq = 5;
    client.localCoreData[CoreSlotId.cgyyOrders] = const FeatureResult.success(
      summary: '1条预约',
      details: <FeatureDetail>[FeatureDetail(title: '沙河研讨室 201')],
    );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(mutationSeq: 5));

    // 水位未变化时跳过本地重读
    expect(await store.syncMutationSeq(), isFalse);
    expect(client.localReadCoreSlots, isEmpty);

    // CLI 完成写操作推进 mutationSeq 到 6
    client.mutationSeq = 6;
    expect(await store.syncMutationSeq(), isTrue);
    expect(store.lastSeenMutationSeq, 6);
    expect(client.localReadCoreSlots, contains(CoreSlotId.cgyyOrders));
    expect(store.cgyyOrders.value.data?.details.single.title, '沙河研讨室 201');
  });

  test('ResourceUpdated 事件精准重读对应 SqliteBacked 槽位并派生更新 courseHub', () async {
    final clock = DateTime.utc(2026, 9, 21, 10, 0);
    final client = FakeBridgeSessionClient();
    client.localCoreData[CoreSlotId.spocAssignments] =
        const FeatureResult.success(
          summary: '1项待办',
          details: <FeatureDetail>[
            FeatureDetail(
              title: '实验二',
              presentation: SpocAssignmentPresentation(
                assignmentId: 'a-2',
                courseId: 'c-1',
                courseName: '计算机网络',
                status: AssignmentSubmissionStatus.unsubmitted,
                statusText: '未提交',
              ),
            ),
          ],
        );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(mutationSeq: 1));

    await store.onResourceUpdated('spoc', mutationSeq: 2, batchFinal: true);
    expect(store.lastSeenMutationSeq, 2);
    expect(store.spocAssignments.value.data?.details.single.title, '实验二');
    expect(store.courseHub.value.hasData, isTrue);
    expect(store.courseHub.value.data!.allAssignments, isNotEmpty);
  });

  test(
    '无初始缓存数据加载时进入 initialLoading（showsSpinner == true），失败后保留旧数据与 issue',
    () async {
      final clock = DateTime.utc(2026, 9, 21, 10, 0);
      final client = FakeBridgeSessionClient();
      final pause = AsyncPause();
      client.corePauseFor = (id) => id == CoreSlotId.ygdk ? pause : null;

      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      final first = store.refreshCoreSlot(CoreSlotId.ygdk);
      await pause.reached;
      expect(store.ygdk.value.activity, SyncActivity.initialLoading);
      expect(store.ygdk.value.showsSpinner, isTrue);
      pause.release();
      await first;
      expect(store.ygdk.value.activity, SyncActivity.idle);
      expect(store.ygdk.value.hasData, isTrue);

      // 后续强刷抛网错时保留旧数据不清空，同时填充 issue
      client.corePauseFor = null;
      client.onFetchCoreSlot = (_, _, _) =>
          throw const BackendException(UbaaErrorCode.networkError);
      await store.refreshCoreSlot(CoreSlotId.ygdk, forceRefresh: true);
      expect(store.ygdk.value.hasData, isTrue);
      expect(store.ygdk.value.issue?.code, UbaaErrorCode.networkError);
      expect(store.ygdk.value.stale, isTrue);
    },
  );

  test(
    '刷新 homeTodos 同步触发 cgyyOrders 刷新，动态键 CgyyOrdersKey 与 ScheduleWeeksKey 响应事件更新',
    () async {
      final clock = DateTime.utc(2026, 9, 21, 11, 0);
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      await store.refreshCoreSlot(CoreSlotId.homeTodos, forceRefresh: true);
      expect(client.fetchedCoreSlots, contains(CoreSlotId.cgyyOrders));

      const cgyyKey = CgyyOrdersKey(page: 1, size: 20);
      const weeksKey = ScheduleWeeksKey('2025-2026-2');
      final cgyySlot = store.dynamicSlot<FeatureResult>(cgyyKey);
      final weeksSlot = store.dynamicSlot<FeatureResult>(weeksKey);
      void noop() {}
      cgyySlot.addListener(noop);
      weeksSlot.addListener(noop);
      addTearDown(() {
        cgyySlot.removeListener(noop);
        weeksSlot.removeListener(noop);
      });

      await store.refreshDynamicSlot<FeatureResult>(cgyyKey);
      await store.refreshDynamicSlot<FeatureResult>(weeksKey);
      expect(client.fetchedDynamicSlots, containsAll([cgyyKey, weeksKey]));
      expect(cgyySlot.value.hasData, isTrue);
      expect(weeksSlot.value.hasData, isTrue);

      client.fetchedDynamicSlots.clear();
      await store.onResourceUpdated('cgyy', mutationSeq: 5, batchFinal: true);
      expect(client.fetchedDynamicSlots, contains(cgyyKey));

      client.fetchedDynamicSlots.clear();
      await store.onResourceUpdated(
        'schedule_import',
        mutationSeq: 6,
        batchFinal: true,
      );
      expect(client.fetchedDynamicSlots, contains(weeksKey));
    },
  );

  test(
    '空待办 BootstrapSnapshot 启动重验后 3 分钟内前台恢复不触发冗余刷新，且刷新后重算 homeTodos',
    () async {
      var clock = DateTime.utc(2026, 9, 21, 8, 0);
      final client = FakeBridgeSessionClient(accountId: 'todo-user');
      client.onProjectHomeTodos = (req) async {
        final hasSpoc =
            req.snapshots[FeatureId.spoc]?.details.isNotEmpty == true;
        if (!hasSpoc) return const <HomeTodo>[];
        return <HomeTodo>[
          HomeTodo(
            id: 'spoc:recomputed',
            feature: FeatureId.spoc,
            title: '刷新后待办',
            subtitle: 'SPOC',
            statusLabel: '未提交',
            timeLabel: '今天 23:59 截止',
            sortTime: clock,
          ),
        ];
      };
      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      void noop() {}
      store.homeTodos.addListener(noop);
      store.scheduleToday.addListener(noop);
      store.scheduleWeeks.addListener(noop);
      store.bykcChosen.addListener(noop);
      store.cgyyOrders.addListener(noop);
      store.exams.addListener(noop);
      addTearDown(() {
        store.homeTodos.removeListener(noop);
        store.scheduleToday.removeListener(noop);
        store.scheduleWeeks.removeListener(noop);
        store.bykcChosen.removeListener(noop);
        store.cgyyOrders.removeListener(noop);
        store.exams.removeListener(noop);
      });

      store.seedFromBootstrap(
        sampleBootstrapData(
          accountId: 'todo-user',
          fetchedAt: clock,
          homeTodos: const <HomeTodo>[],
        ),
      );
      await store.revalidateHomeOnStartup();
      expect(store.homeTodos.value.data, isEmpty);
      expect(store.homeTodos.value.stale, isFalse);

      client.fetchedCoreSlots.clear();
      clock = clock.add(const Duration(minutes: 1));
      await store.revalidateStaleVisible();
      expect(client.fetchedCoreSlots, isEmpty);

      // 当 SPOC 更新并刷新 homeTodos 时，recompute 生成最新待办并保留 importedSchedule 于清理后
      client.remoteCoreData[CoreSlotId.spocAssignments] =
          const FeatureResult.success(
            summary: '1项',
            details: <FeatureDetail>[FeatureDetail(title: '新作业')],
          );
      await store.refreshCoreSlot(CoreSlotId.homeTodos, forceRefresh: true);
      expect(store.homeTodos.value.data?.single.id, 'spoc:recomputed');

      store.importedSchedule.seed(const <CourseHubWeek>[
        CourseHubWeek(
          startDate: '2026-09-01',
          endDate: '2026-09-07',
          slots: [],
        ),
      ], updatedAt: clock);
      store.clearBusinessSlots();
      expect(store.homeTodos.value.data, isNull);
      expect(store.importedSchedule.value.data, hasLength(1));
    },
  );

  test(
    'P0-1: JudgeSummariesKey 可见时收到 ResourceUpdated("judge") 仅读本地 SQLite，不自激无限重扫',
    () async {
      final clock = DateTime.utc(2026, 9, 21, 9, 0);
      final client = FakeBridgeSessionClient(accountId: 'judge-loop-user');
      const key = JudgeSummariesKey(includeExpired: true);
      client.remoteDynamicData[key] = const FeatureResult.success(
        summary: '2项',
        details: <FeatureDetail>[FeatureDetail(title: '希冀作业 1')],
      );
      client.localDynamicData[key] = const FeatureResult.success(
        summary: '2项',
        details: <FeatureDetail>[
          FeatureDetail(title: '希冀作业 1'),
          FeatureDetail(title: '希冀作业 2'),
        ],
      );
      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      void noop() {}
      final slot = store.dynamicSlot<FeatureResult>(key);
      slot.addListener(noop);
      addTearDown(() => slot.removeListener(noop));

      await store.refreshDynamicSlot<FeatureResult>(key, forceRefresh: true);
      expect(client.fetchedDynamicSlots, [key]);
      client.fetchedDynamicSlots.clear();

      await store.onResourceUpdated('judge', mutationSeq: 9, batchFinal: true);
      expect(
        client.fetchedDynamicSlots,
        isEmpty,
        reason: '扫描器终态事件不得再次触发在线 scanJudge 死循环',
      );
      expect(slot.value.data?.details, hasLength(2));
    },
  );

  test('P0-1: 渐进批次 batchFinal=false 在扫描在途期间写入部分结果且保留 loading 态', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 5);
    final client = FakeBridgeSessionClient(accountId: 'spoc-progress');
    final gate = Completer<Object?>();
    client.onFetchCoreSlot = (id, forceRefresh, cancellation) {
      if (id == CoreSlotId.spocAssignments) return gate.future;
      return Future<Object?>.value(null);
    };
    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);

    final pending = store.refreshCoreSlot(
      CoreSlotId.spocAssignments,
      userInitiated: false,
      forceRefresh: true,
    );
    expect(store.spocAssignments.hasInFlight, isTrue);

    client.localCoreData[CoreSlotId.spocAssignments] =
        const FeatureResult.success(
          summary: '1项(部分)',
          details: <FeatureDetail>[FeatureDetail(title: '首批作业')],
        );
    await store.onResourceUpdated('spoc', mutationSeq: 2, batchFinal: false);
    expect(store.spocAssignments.value.data?.details.single.title, '首批作业');
    expect(store.spocAssignments.hasInFlight, isTrue);
    expect(store.spocAssignments.value.isBusy, isTrue);

    gate.complete(
      const FeatureResult.success(
        summary: '2项',
        details: <FeatureDetail>[
          FeatureDetail(title: '首批作业'),
          FeatureDetail(title: '第二批作业'),
        ],
      ),
    );
    await pending;
    expect(store.spocAssignments.value.data?.details, hasLength(2));
    expect(store.spocAssignments.value.activity, SyncActivity.idle);
  });

  test(
    'P0-5 & P1-1: syncMutationSeq 标脏 CLI 删除的缓存槽位，resetAll 清空 accountScope',
    () async {
      final clock = DateTime.utc(2026, 9, 21, 10, 0);
      final client = FakeBridgeSessionClient(accountId: 'cli-sync');
      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      store.cgyyOrders.seed(
        const FeatureResult.success(
          summary: '1条预约',
          details: <FeatureDetail>[FeatureDetail(title: '旧预约')],
        ),
        updatedAt: clock,
        stale: false,
      );
      const dynKey = CgyyOrdersKey(hangzhou: false, page: 1, size: 10);
      final dynSlot = store.dynamicSlot<FeatureResult>(dynKey);
      dynSlot.seed(
        const FeatureResult.success(
          summary: '1条预约',
          details: <FeatureDetail>[FeatureDetail(title: '旧预约')],
        ),
        updatedAt: clock,
        stale: false,
      );

      client.mutationSeq = 5;
      // 本地缓存已被 CLI 删除，readLocalCoreSlot / readLocalDynamicSlot 均返回 null。
      final changed = await store.syncMutationSeq();
      expect(changed, isTrue);
      expect(store.cgyyOrders.value.stale, isTrue);
      expect(dynSlot.value.stale, isTrue);

      store.setAccountScope(
        const AccountScope(
          academic: StudentKind.graduate,
          detectedCampus: CampusArea.hangzhou,
        ),
      );
      store.resetAll();
      expect(store.accountScopeSnapshot, AccountScope.initial);
    },
  );
}
