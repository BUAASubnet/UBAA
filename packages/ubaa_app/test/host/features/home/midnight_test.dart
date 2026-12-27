import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('跨校园午夜前台恢复立即隐藏昨天课表，且仅由重验请求一次今天数据', () async {
    var now = DateTime.utc(2026, 12, 7, 15, 59);
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-midnight',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);
    ReadResult<BridgeTodaySchedule> schedule(String title) =>
        ReadResult<BridgeTodaySchedule>(
          data: BridgeTodaySchedule(
            classes: [TodayClass(bizName: title)],
            date: homeDateKey(homeCampusTime(now)),
          ),
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: now,
            complete: true,
            savedForOffline: true,
            scopeDate: homeDateKey(homeCampusTime(now)),
          ),
        );
    session.store.scheduleToday.seed(schedule('昨天的课程'), updatedAt: now);
    bindings.onHomeVisibilityChanged(true);
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes.single.bizName,
      '昨天的课程',
    );

    final pause = AsyncPause();
    client.corePauseFor = (id) => id == CoreSlotId.scheduleToday ? pause : null;
    now = now.add(const Duration(minutes: 2));
    client.remoteCoreData[CoreSlotId.scheduleToday] = schedule('今天的课程');

    final resumeFuture = session.onForegroundResumed();
    bindings.onForegroundResumed();
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes ?? const [],
      isEmpty,
    );

    await pause.reached;
    pause.release();
    await resumeFuture;
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes.single.bizName,
      '今天的课程',
    );
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleToday),
      hasLength(1),
    );
  });

  test(
    '跨日 0ms 优先从 importedSchedule 投影今天课表，其次从同周 scheduleWeek 投影且不跨周误投',
    () async {
      var now = DateTime.utc(2026, 12, 7, 1, 0); // 2026-12-07 09:00 CST (周一)
      final client = FakeBridgeSessionClient();
      final session = AppSession(
        configDir: '/tmp/ubaa-test-crossday-projection',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        now: () => now,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      final bindings = HostSessionBindings(session: session, now: () => now);
      addTearDown(bindings.dispose);

      ReadResult<BridgeTodaySchedule> yesterdaySchedule(DateTime at) =>
          ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(
              classes: const [
                TodayClass(bizName: '昨天的课程', time: '08:00-11:35', place: '一教'),
              ],
              date: homeDateKey(homeCampusTime(at)),
            ),
            evidence: DataEvidence(
              accountId: 'id',
              origin: DataOrigin.online,
              fetchedAt: at,
              complete: true,
              savedForOffline: true,
              scopeDate: homeDateKey(homeCampusTime(at)),
            ),
          );

      const weeks = ReadResult<List<Week>>(
        data: [
          Week(
            serialNumber: 14,
            name: '第14周',
            startDate: '2026-11-30',
            endDate: '2026-12-06',
            curWeek: false,
            term: '2026-2027-1',
          ),
          Week(
            serialNumber: 15,
            name: '第15周',
            startDate: '2026-12-07',
            endDate: '2026-12-13',
            curWeek: true,
            term: '2026-2027-1',
          ),
        ],
      );

      session.store.scheduleToday.seed(yesterdaySchedule(now), updatedAt: now);
      session.store.scheduleWeeks.seed(weeks, updatedAt: now);
      session.store.importedSchedule.seed(const [
        BridgeCourseHubWeek(
          week: Week(
            serialNumber: 15,
            name: '第15周',
            startDate: '2026-12-07',
            endDate: '2026-12-13',
            curWeek: true,
            term: '2026-2027-1',
          ),
          schedule: WeeklySchedule(
            code: '15',
            name: '第15周',
            sectionTimes: [],
            arrangedList: [
              CourseClass(
                courseCode: 'CS101',
                courseName: '导入课表周二课程',
                dayOfWeek: 2,
                beginTime: '10:00',
                endTime: '11:35',
                placeName: '沙河三教',
              ),
            ],
          ),
        ),
      ], updatedAt: now);
      session.store.scheduleWeek.seed(
        ReadResult<WeeklySchedule>(
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: now,
            complete: true,
            savedForOffline: true,
          ),
          data: const WeeklySchedule(
            code: '15',
            name: '第15周',
            sectionTimes: [],
            arrangedList: [
              CourseClass(
                courseCode: 'CS202',
                courseName: '周课表周二课程',
                dayOfWeek: 2,
                beginTime: '14:00',
                endTime: '15:35',
                placeName: '学院路新主楼',
              ),
            ],
          ),
        ),
        updatedAt: now,
      );

      bindings.onHomeVisibilityChanged(true);
      expect(
        bindings
            .homeState
            .value
            .schedule
            .slot
            .data
            ?.data
            .classes
            .single
            .bizName,
        '昨天的课程',
      );

      // 1. 跨入周二：优先命中 importedSchedule，0ms 展示周二课程且不额外触发远端抓取。
      now = DateTime.utc(2026, 12, 7, 16, 1); // 2026-12-08 00:01 CST (周二)
      bindings.onForegroundResumed();
      final fromImported = bindings.homeState.value.schedule;
      expect(fromImported.date, '2026-12-08');
      expect(fromImported.tomorrow, isFalse);
      expect(fromImported.slot.stale, isTrue);
      expect(fromImported.slot.data?.data.classes.single.bizName, '导入课表周二课程');
      expect(client.fetchedCoreSlots, isEmpty);

      // 2. 无 importedSchedule 时回退到同周 scheduleWeek 投影。
      session.store.importedSchedule.reset();
      final fromWeek = bindings.homeState.value.schedule;
      expect(fromWeek.date, '2026-12-08');
      expect(fromWeek.tomorrow, isFalse);
      expect(fromWeek.slot.stale, isTrue);
      expect(fromWeek.slot.data?.data.classes.single.bizName, '周课表周二课程');

      // 3. 跨周（周日 -> 下周一）时，旧周 scheduleWeek 不得误投到新周周一。
      final sunday = DateTime.utc(2026, 12, 6, 15, 59); // 2026-12-06 23:59 CST
      session.store.scheduleToday.seed(
        yesterdaySchedule(sunday),
        updatedAt: sunday,
      );
      session.store.scheduleWeek.seed(
        ReadResult<WeeklySchedule>(
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: sunday,
            complete: true,
            savedForOffline: true,
          ),
          data: const WeeklySchedule(
            code: '14',
            name: '第14周',
            sectionTimes: [],
            arrangedList: [
              CourseClass(
                courseCode: 'CS014',
                courseName: '第14周周一课程',
                dayOfWeek: 1,
                beginTime: '08:00',
                endTime: '09:35',
                placeName: '旧教室',
              ),
            ],
          ),
        ),
        updatedAt: sunday,
      );
      now = DateTime.utc(2026, 12, 6, 16, 1); // 2026-12-07 00:01 CST (第15周周一)
      bindings.onForegroundResumed();
      expect(
        bindings.homeState.value.schedule.slot.data?.data.classes ?? const [],
        isEmpty,
      );
    },
  );

  test('前台停留跨校园午夜时由边界定时器自动刷新 scheduleToday', () {
    fakeAsync((time) {
      final clock = time.getClock(
        DateTime.utc(2026, 12, 7, 15, 59, 59),
      ); // 23:59:59 CST
      final client = FakeBridgeSessionClient();
      final session = AppSession(
        configDir: '/tmp/ubaa-test-midnight-boundary',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        now: clock.now,
      );
      unawaited(session.bootstrap(triggerStartupRevalidation: false));
      time.flushMicrotasks();
      final bindings = HostSessionBindings(session: session, now: clock.now);

      ReadResult<BridgeTodaySchedule> schedule(String title, DateTime at) =>
          ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(
              classes: [TodayClass(bizName: title)],
              date: homeDateKey(homeCampusTime(at)),
            ),
            evidence: DataEvidence(
              accountId: 'id',
              origin: DataOrigin.online,
              fetchedAt: at,
              complete: true,
              savedForOffline: true,
              scopeDate: homeDateKey(homeCampusTime(at)),
            ),
          );

      final seededAt = clock.now();
      session.store.scheduleToday.seed(
        schedule('昨天的课程', seededAt),
        updatedAt: seededAt,
      );
      bindings.onHomeVisibilityChanged(true);
      time.flushMicrotasks();

      client.remoteCoreData[CoreSlotId.scheduleToday] = schedule(
        '今天的课程',
        DateTime.utc(2026, 12, 7, 16, 0, 1),
      );
      time.elapse(const Duration(seconds: 2));

      expect(
        client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleToday),
        hasLength(1),
      );
      expect(
        bindings
            .homeState
            .value
            .schedule
            .slot
            .data
            ?.data
            .classes
            .single
            .bizName,
        '今天的课程',
      );

      bindings.dispose();
      unawaited(session.dispose());
      time.flushMicrotasks();
    });
  });

  test('课程与签到时间边界触发首页重算（含投影课程与后台暂停定时器）', () {
    fakeAsync((time) {
      final clock = time.getClock(
        DateTime.utc(2026, 12, 8, 0, 59, 59),
      ); // 08:59:59 CST
      final client = FakeBridgeSessionClient();
      final session = AppSession(
        configDir: '/tmp/ubaa-test-boundary',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        now: clock.now,
      );
      unawaited(session.bootstrap(triggerStartupRevalidation: false));
      time.flushMicrotasks();
      final bindings = HostSessionBindings(session: session, now: clock.now);

      // 使用 importedSchedule 投影课程（scheduleToday 为跨日旧数据），验证投影课程也能排程课程边界。
      final yesterday = DateTime.utc(2026, 12, 7, 1, 0);
      session.store.scheduleToday.seed(
        ReadResult<BridgeTodaySchedule>(
          data: const BridgeTodaySchedule(
            classes: [TodayClass(bizName: '昨日旧课')],
            date: '2026-12-07',
          ),
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: yesterday,
            complete: true,
            savedForOffline: true,
            scopeDate: '2026-12-07',
          ),
        ),
        updatedAt: yesterday,
      );
      session.store.importedSchedule.seed(const [
        BridgeCourseHubWeek(
          week: Week(
            serialNumber: 15,
            name: '第15周',
            startDate: '2026-12-07',
            endDate: '2026-12-13',
            curWeek: true,
            term: '2026-2027-1',
          ),
          schedule: WeeklySchedule(
            code: '15',
            name: '第15周',
            sectionTimes: [],
            arrangedList: [
              CourseClass(
                courseCode: 'MATH101',
                courseName: '高等数学',
                dayOfWeek: 2,
                beginTime: '09:00',
                endTime: '10:35',
                placeName: '一教',
              ),
            ],
          ),
        ),
      ], updatedAt: clock.now());

      session.syncOfflineState(online: false);
      bindings.onHomeVisibilityChanged(true);
      time.flushMicrotasks();
      expect(
        bindings
            .homeState
            .value
            .schedule
            .slot
            .data
            ?.data
            .classes
            .single
            .bizName,
        '高等数学',
      );
      expect(bindings.homeState.value.now, DateTime(2026, 12, 8, 0, 59));

      // 推进 2 秒越过 09:00 课程开始边界，触发首页重算。
      time.elapse(const Duration(seconds: 2));
      expect(bindings.homeState.value.now, DateTime(2026, 12, 8, 1, 0));

      // 退后台后取消边界定时器：即使跨过课程结束与午夜也不会提前触发刷新。
      session.syncOfflineState(online: true);
      client.fetchedCoreSlots.clear();
      bindings.onBackgrounded();
      time.elapse(const Duration(hours: 20));
      expect(client.fetchedCoreSlots, isEmpty);

      bindings.dispose();
      unawaited(session.dispose());
      time.flushMicrotasks();
    });
  });

  test('在其他标签页跨午夜恢复后切回首页触发一次 scheduleToday 刷新', () async {
    var now = DateTime.utc(2026, 12, 7, 15, 59); // 23:59 CST
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-tab-switch-midnight',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);

    ReadResult<BridgeTodaySchedule> schedule(String title, DateTime at) =>
        ReadResult<BridgeTodaySchedule>(
          data: BridgeTodaySchedule(
            classes: [TodayClass(bizName: title)],
            date: homeDateKey(homeCampusTime(at)),
          ),
          evidence: DataEvidence(
            accountId: 'id',
            origin: DataOrigin.online,
            fetchedAt: at,
            complete: true,
            savedForOffline: true,
            scopeDate: homeDateKey(homeCampusTime(at)),
          ),
        );

    session.store.scheduleToday.seed(schedule('昨天的课程', now), updatedAt: now);
    bindings.onHomeVisibilityChanged(true);
    // 切到学习页（首页不可见）。
    bindings.onHomeVisibilityChanged(false);

    // 跨过午夜并在学习页恢复前台：首页不可见，因此不拉 scheduleToday。
    now = DateTime.utc(2026, 12, 7, 16, 1); // 00:01 CST
    client.remoteCoreData[CoreSlotId.scheduleToday] = schedule('今天的课程', now);
    await session.onForegroundResumed();
    bindings.onForegroundResumed();
    expect(client.fetchedCoreSlots, isEmpty);

    // 切回首页（invisible -> visible）：应自动触发恰好 1 次 scheduleToday 拉取。
    bindings.onHomeVisibilityChanged(true);
    await Future<void>.delayed(Duration.zero);
    expect(
      client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleToday),
      hasLength(1),
    );
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes.single.bizName,
      '今天的课程',
    );
  });

  test('已滚动至明日课表时，静默重验与下拉刷新不回退今日课表；首次加载或失败不滚动', () async {
    // 2026-12-08 21:00 CST（周二晚，当日课程已结束）
    final now = DateTime.utc(2026, 12, 8, 13, 0);
    final pause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..corePauseFor = ((id) => id == CoreSlotId.scheduleToday ? pause : null);
    const week15 = Week(
      serialNumber: 15,
      name: '第15周',
      startDate: '2026-12-07',
      endDate: '2026-12-13',
      curWeek: true,
      term: '2026-2027-1',
    );
    final todayDone = ReadResult<BridgeTodaySchedule>(
      data: const BridgeTodaySchedule(
        date: '2026-12-08',
        classes: [
          TodayClass(bizName: '早八高数', time: '08:00-09:35', place: '一教'),
        ],
      ),
      evidence: DataEvidence(
        accountId: 'id',
        origin: DataOrigin.persisted,
        fetchedAt: now.subtract(const Duration(hours: 2)),
        complete: true,
        savedForOffline: true,
        scopeDate: '2026-12-08',
      ),
    );
    final weekSchedule = ReadResult<WeeklySchedule>(
      data: const WeeklySchedule(
        code: '15',
        name: '第15周',
        sectionTimes: [],
        arrangedList: [
          CourseClass(
            courseCode: 'CS301',
            courseName: '周三操作系统',
            dayOfWeek: 3,
            beginTime: '10:00',
            endTime: '11:35',
            placeName: '新主楼',
          ),
        ],
      ),
      evidence: DataEvidence(
        accountId: 'id',
        origin: DataOrigin.persisted,
        fetchedAt: now.subtract(const Duration(hours: 2)),
        complete: true,
        savedForOffline: true,
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-test-tomorrow-reval',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: {
          'fixture-user': BootstrapData(
            todaySchedule: todayDone,
            weekSchedule: weekSchedule,
            currentWeek: week15,
            homeTodos: const [],
            mutationSeq: 1,
            accountEpoch: 1,
            fetchedAt: now,
          ),
        },
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);

    // 冷启动首帧尚未加载完整 scheduleWeeks，但已有 bootstrap.currentWeek 与 weekSchedule：
    // 应直接显示明日课表与第 15 周，且不阻碍 scheduleWeeks 完整列表回填。
    expect(session.store.scheduleWeeks.value.hasData, isFalse);
    expect(bindings.homeState.value.schedule.tomorrow, isTrue);
    expect(bindings.homeState.value.schedule.date, '2026-12-09');
    expect(bindings.homeState.value.schedule.week?.serialNumber, 15);
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes.single.bizName,
      '周三操作系统',
    );
    expect(session.store.currentAgendaTerm, '2026-2027-1');

    // 后台静默重验进行中：不应回退成今日课表。
    final silentRefresh = session.store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      userInitiated: false,
      forceRefresh: false,
    );
    await pause.reached;
    expect(
      session.store.scheduleToday.value.activity,
      SyncActivity.silentRevalidating,
    );
    expect(bindings.homeState.value.schedule.tomorrow, isTrue);
    expect(bindings.homeState.value.schedule.date, '2026-12-09');
    client.remoteCoreData[CoreSlotId.scheduleToday] = todayDone;
    pause.release();
    await silentRefresh;

    // 手动下拉刷新进行中：已有完整今日数据，同样保持明日课表不闪回。
    final pullPause = AsyncPause();
    client.corePauseFor = (id) =>
        id == CoreSlotId.scheduleToday ? pullPause : null;
    final userRefresh = session.store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      userInitiated: true,
      forceRefresh: true,
    );
    await pullPause.reached;
    expect(
      session.store.scheduleToday.value.activity,
      SyncActivity.userRefreshing,
    );
    expect(bindings.homeState.value.schedule.tomorrow, isTrue);
    pullPause.release();
    await userRefresh;

    // 明确出错时不再滚动至明日课表。
    session.store.scheduleToday.recordFailure(
      const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络异常',
        message: '请重试',
      ),
    );
    expect(bindings.homeState.value.schedule.tomorrow, isFalse);

    // 清缓存并进入无数据首次加载：不滚动，且 bootstrapCurrentWeek 一并清理。
    session.store.clearBusinessSlots();
    expect(session.store.bootstrapCurrentWeek, isNull);
    final initPause = AsyncPause();
    client.corePauseFor = (id) =>
        id == CoreSlotId.scheduleToday ? initPause : null;
    final initialLoad = session.store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      userInitiated: false,
      forceRefresh: true,
    );
    await initPause.reached;
    expect(
      session.store.scheduleToday.value.activity,
      SyncActivity.initialLoading,
    );
    expect(bindings.homeState.value.schedule.tomorrow, isFalse);
    initPause.release();
    await initialLoad;
  });

  test('冷启动凭 bootstrap.currentWeek 首帧显示周次与同周跨日课表，且完整周次列表可正常回填', () async {
    // 2026-12-08 09:00 CST（周二早），scheduleToday 仍停留在周一（跨日）
    final now = DateTime.utc(2026, 12, 8, 1, 0);
    final monday = DateTime.utc(2026, 12, 7, 1, 0);
    const week15 = Week(
      serialNumber: 15,
      name: '第15周',
      startDate: '2026-12-07',
      endDate: '2026-12-13',
      curWeek: true,
      term: '2026-2027-1',
    );
    const week16 = Week(
      serialNumber: 16,
      name: '第16周',
      startDate: '2026-12-14',
      endDate: '2026-12-20',
      curWeek: false,
      term: '2026-2027-1',
    );
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-test-bootstrap-current-week',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: {
          'fixture-user': BootstrapData(
            todaySchedule: ReadResult<BridgeTodaySchedule>(
              data: const BridgeTodaySchedule(
                date: '2026-12-07',
                classes: [TodayClass(bizName: '周一旧课', time: '08:00-09:35')],
              ),
              evidence: DataEvidence(
                accountId: 'id',
                origin: DataOrigin.persisted,
                fetchedAt: monday,
                complete: true,
                savedForOffline: true,
                scopeDate: '2026-12-07',
              ),
            ),
            weekSchedule: ReadResult<WeeklySchedule>(
              data: const WeeklySchedule(
                code: '15',
                name: '第15周',
                sectionTimes: [],
                arrangedList: [
                  CourseClass(
                    courseCode: 'EE201',
                    courseName: '周二信号系统',
                    dayOfWeek: 2,
                    beginTime: '10:00',
                    endTime: '11:35',
                    placeName: '沙河主楼',
                  ),
                ],
              ),
              evidence: DataEvidence(
                accountId: 'id',
                origin: DataOrigin.persisted,
                fetchedAt: monday,
                complete: true,
                savedForOffline: true,
              ),
            ),
            currentWeek: week15,
            homeTodos: const [],
            mutationSeq: 1,
            accountEpoch: 1,
            fetchedAt: now,
          ),
        },
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
      now: () => now,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);

    // 首帧即可从 bootstrap.currentWeek + weekSchedule 投影跨日周二课表并显示第 15 周。
    expect(bindings.homeState.value.schedule.date, '2026-12-08');
    expect(bindings.homeState.value.schedule.tomorrow, isFalse);
    expect(bindings.homeState.value.schedule.week?.serialNumber, 15);
    expect(
      bindings.homeState.value.schedule.slot.data?.data.classes.single.bizName,
      '周二信号系统',
    );
    expect(session.store.scheduleWeeks.value.hasData, isFalse);

    // 后续本地/网络回填完整周次列表不被 bootstrapCurrentWeek 阻碍。
    client.localCoreData[CoreSlotId.scheduleWeeks] = ReadResult<List<Week>>(
      data: const [week15, week16],
      evidence: DataEvidence(
        accountId: 'id',
        origin: DataOrigin.persisted,
        fetchedAt: monday,
        complete: true,
        savedForOffline: true,
      ),
    );
    await session.store.reloadSqliteBackedFromLocalCache(const [
      CoreSlotId.scheduleWeeks,
    ]);
    expect(session.store.scheduleWeeks.value.data?.data, [week15, week16]);
  });
}
