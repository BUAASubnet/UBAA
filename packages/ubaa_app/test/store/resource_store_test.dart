import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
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

  test('常驻数据订阅不会让隐藏的校园资源参与前台重验', () async {
    final client = FakeBridgeSessionClient();
    final now = DateTime.utc(2026, 9, 21);
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    store.campusProfile.seed(
      const UserSummary(username: 'fixture'),
      updatedAt: now.subtract(const Duration(hours: 1)),
    );
    store.campusProfile.addListener(() {});
    expect(store.campusProfile.isVisible, isFalse);
    await store.revalidateStaleVisible();
    expect(client.fetchedCoreSlots, isEmpty);
  });

  test('迟到的首页待办投影不能覆盖更新输入的结果', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final first = Completer<List<HomeTodo>?>();
    final second = Completer<List<HomeTodo>?>();
    final started = Completer<void>();
    var calls = 0;
    client.onProjectHomeTodos = (_) {
      if (calls++ == 0) {
        started.complete();
        return first.future;
      }
      return second.future;
    };
    final earlier = store.recomputeHomeTodosLocal();
    await started.future;
    final later = store.recomputeHomeTodosLocal();
    second.complete(const []);
    await later;
    final latest = store.homeTodos.value;
    first.complete(const []);
    await earlier;
    expect(store.homeTodos.value, same(latest));
  });

  test('确认校区前保留待定，完整空缓存刷新失败后保留原观测', () async {
    var now = DateTime.utc(2026, 12, 8);
    final at = now.subtract(const Duration(hours: 1));
    final cachedEvidence = DataEvidence(
      accountId: 'fixture',
      origin: DataOrigin.persisted,
      fetchedAt: at,
      complete: true,
      savedForOffline: true,
    );
    final cached = ReadResult<List<Week>>(
      data: const <Week>[],
      evidence: cachedEvidence,
    );
    final client = FakeBridgeSessionClient()
      ..onProjectHomeTodos = (_) async => const [];
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    store.scheduleWeeks.seed(cached, updatedAt: at);
    store.spocAssignments.seed(
      ReadResult<SpocAssignments>(
        data: const SpocAssignments(
          termCode: '',
          assignments: <SpocAssignmentSummary>[],
        ),
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    store.judgeSummaries.seed(
      ReadResult<List<JudgeAssignmentSummary>>(
        data: const <JudgeAssignmentSummary>[],
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    final cachedExams = ReadResult<ExamArrangement>(
      data: const ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      evidence: cachedEvidence,
    );
    store.exams.seed(cachedExams, updatedAt: at);
    store.bykcChosen.seed(
      ReadResult<List<BykcChosenCourse>>(
        data: const <BykcChosenCourse>[],
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    store.cgyyOrders.seed(
      ReadResult<CgyyOrdersPage>(
        data: const CgyyOrdersPage(
          complete: true,
          content: <CgyyOrder>[],
          totalElements: 0,
          totalPages: 0,
          size: 20,
          number: 0,
        ),
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    store.ygdk.seed(
      ReadResult<YgdkOverview>(
        data: const YgdkOverview(
          complete: true,
          retainedCounts: false,
          summary: YgdkTermSummary(termCount: 0, termCountUnobserved: false),
          classifyId: 0,
          classifyName: '',
          defaultItemId: 0,
          defaultItemName: '',
          items: <YgdkItem>[],
        ),
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    store.signinToday.seed(
      ReadResult<List<SigninClass>>(
        data: const <SigninClass>[],
        evidence: cachedEvidence,
      ),
      updatedAt: at,
    );
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.undergraduate,
      ),
    );
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.waiting);
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
      ),
    );
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.cached);
    now = now.add(const Duration(minutes: 1));
    client.onFetchCoreSlot = (_, _, _) async =>
        throw const BackendException(UbaaErrorCode.networkError);
    await store.refreshCoreSlot(CoreSlotId.homeTodos);
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.cached);
    expect(store.homeTodos.value.data, isEmpty);
    expect(store.homeTodos.value.updatedAt, at);
    expect(store.exams.value.updatedAt, at);
    expect(store.exams.value.data, same(cachedExams));
    expect(store.exams.value.issue?.code, UbaaErrorCode.networkError);
  });

  test('日程覆盖读取失败时继续显示已核对的待办', () async {
    final client = _OverlayClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await store.recomputeHomeTodosLocal();
    final previous = store.homeTodos.value;
    client.overlayFailed = true;
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.data, same(previous.data));
    expect(store.homeTodos.value.updatedAt, previous.updatedAt);
    final issue = store.homeTodos.value.issue;
    expect(issue?.code, UbaaErrorCode.timeout);
    expect(issue?.kind, UbaaErrorKind.internal);
    expect(issue?.retryable, isTrue);
  });

  test('同轮多个首页资源事件合并后应用全部来源', () async {
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final requests = <HomeTodoRequest>[];
    client.onProjectHomeTodos = (request) async {
      requests.add(request);
      return const [];
    };
    client.localCoreData[CoreSlotId.spocAssignments] =
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '',
            assignments: <SpocAssignmentSummary>[],
          ),
        );
    client.localCoreData[CoreSlotId.judgeSummaries] =
        const ReadResult<List<JudgeAssignmentSummary>>(
          data: <JudgeAssignmentSummary>[],
        );
    await Future.wait([
      store.onResourceUpdated('spoc', mutationSeq: 1, batchFinal: false),
      store.onResourceUpdated('judge', mutationSeq: 2, batchFinal: false),
    ]);
    expect(requests, hasLength(1));
    expect(requests.single.spocAssignments?.hasData, isTrue);
    expect(requests.single.judgeSummaries?.hasData, isTrue);
  });

  test('SPOC 新学期部分扫描保留旧学期完整结果和原时间', () async {
    final client = FakeBridgeSessionClient();
    final at = DateTime.utc(2026, 12, 8);
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    DataEvidence evidence(bool complete) => DataEvidence(
      accountId: 'fixture',
      origin: DataOrigin.online,
      fetchedAt: at,
      complete: complete,
      savedForOffline: complete,
    );
    final old = ReadResult<SpocAssignments>(
      evidence: evidence(true),
      data: const SpocAssignments(
        termCode: 'previous',
        assignments: <SpocAssignmentSummary>[
          SpocAssignmentSummary(
            assignmentId: 'old-1',
            courseId: 'c-old',
            courseName: '旧课',
            title: '上学期作业',
            submissionStatus: SpocSubmissionStatus.unsubmitted,
            submissionStatusText: '未提交',
          ),
        ],
      ),
    );
    store.spocAssignments.seed(old, updatedAt: at);
    client.remoteCoreData[CoreSlotId.spocAssignments] =
        ReadResult<SpocAssignments>(
          evidence: evidence(false),
          data: const SpocAssignments(
            termCode: 'current',
            assignments: <SpocAssignmentSummary>[
              SpocAssignmentSummary(
                assignmentId: 'cur-1',
                courseId: 'c-cur',
                courseName: '新课',
                title: '本学期部分作业',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          ),
          partialError: const UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            title: '读取不完整',
            message: '合成部分结果',
          ),
        );
    await store.refreshCoreSlot(CoreSlotId.spocAssignments);
    final state = store.spocAssignments.value;
    expect(state.data, same(old));
    expect(state.updatedAt, at);
    expect(state.issue, isNotNull);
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

  test('SWR 策略：仅重验失效的可见槽位，手动刷新仍可强制读取', () async {
    final clock = DateTime.utc(2026, 9, 21, 8, 0);
    final client = FakeBridgeSessionClient();
    client.remoteCoreData[CoreSlotId.scheduleToday] =
        const ReadResult<BridgeTodaySchedule>(
          data: BridgeTodaySchedule(
            date: '2026-09-21',
            classes: <TodayClass>[TodayClass(bizName: '编译原理')],
          ),
        );
    client.remoteCoreData[CoreSlotId.exams] = const ReadResult<ExamArrangement>(
      data: ExamArrangement(
        arranged: <Exam>[Exam(courseName: '操作系统期末')],
        notArranged: <Exam>[],
      ),
    );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);

    store.scheduleToday.setPinnedVisible(true);
    store.exams.setPinnedVisible(true);
    // grades 无监听者（不可见）
    store.grades.seed(
      const ReadResult<GradeData>(
        data: GradeData(termCode: '', grades: <Grade>[]),
      ),
      updatedAt: clock,
      stale: true,
    );

    // 首次拉取 scheduleToday 与 exams
    await store.refreshCoreSlot(CoreSlotId.scheduleToday);
    await store.refreshCoreSlot(CoreSlotId.exams);
    expect(client.fetchedCoreSlots, [
      CoreSlotId.scheduleToday,
      CoreSlotId.exams,
    ]);
    expect(store.scheduleToday.value.data?.data.classes.single.bizName, '编译原理');
    expect(store.scheduleToday.value.showsSpinner, isFalse);

    client.fetchedCoreSlots.clear();
    store.scheduleToday.markStale();
    store.exams.markStale();
    await store.revalidateStaleVisible();
    expect(
      client.fetchedCoreSlots,
      unorderedEquals([CoreSlotId.scheduleToday, CoreSlotId.exams]),
    );
    expect(client.fetchedCoreSlots, isNot(contains(CoreSlotId.grades)));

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

    store.scheduleToday.setPinnedVisible(false);
    store.exams.setPinnedVisible(false);
  });

  test('未观测到的空研讨室订单不会替换已有完整订单', () async {
    final now = DateTime.utc(2026, 9, 21);
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    const old = ReadResult<CgyyOrdersPage>(
      data: CgyyOrdersPage(
        complete: true,
        content: [
          CgyyOrder(
            id: 1,
            venueName: '沙河研讨室 201',
            cancelEligibility: ActionEligibility.unknown,
          ),
        ],
        totalElements: 1,
        totalPages: 1,
        size: 20,
        number: 0,
      ),
    );
    store.cgyyOrders.seed(old, updatedAt: now);
    client.remoteCoreData[CoreSlotId.cgyyOrders] = ReadResult<CgyyOrdersPage>(
      data: const CgyyOrdersPage(
        complete: false,
        content: <CgyyOrder>[],
        totalElements: 0,
        totalPages: 0,
        size: 20,
        number: 0,
      ),
      partialError: const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '读取不完整',
        message: '订单范围未观测。',
        retryable: true,
      ),
      evidence: DataEvidence(
        origin: DataOrigin.online,
        fetchedAt: now,
        complete: false,
        savedForOffline: false,
        accountId: 'fixture',
      ),
    );
    await store.refreshCoreSlot(CoreSlotId.cgyyOrders, forceRefresh: true);
    expect(store.cgyyOrders.value.data, same(old));
    expect(
      store.cgyyOrders.value.issue?.code,
      UbaaErrorCode.upstreamUnavailable,
    );

    client.remoteCoreData[CoreSlotId.cgyyOrders] =
        const ReadResult<CgyyOrdersPage>(
          data: CgyyOrdersPage(
            complete: true,
            content: <CgyyOrder>[],
            totalElements: 0,
            totalPages: 0,
            size: 20,
            number: 0,
          ),
        );
    await store.refreshCoreSlot(CoreSlotId.cgyyOrders, forceRefresh: true);
    expect(store.cgyyOrders.value.data?.data.content, isEmpty);
  });

  test('reloadAllLocalAndMarkDynamicStale 立即重读受影响的 SqliteBacked 槽位', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient();
    client.localCoreData[CoreSlotId.cgyyOrders] =
        const ReadResult<CgyyOrdersPage>(
          data: CgyyOrdersPage(
            complete: true,
            content: <CgyyOrder>[
              CgyyOrder(
                id: 1,
                venueName: '沙河研讨室 201',
                cancelEligibility: ActionEligibility.unknown,
              ),
            ],
            totalElements: 1,
            totalPages: 1,
            size: 20,
            number: 0,
          ),
        );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(mutationSeq: 5));

    await store.reloadAllLocalAndMarkDynamicStale();
    expect(client.localReadCoreSlots, contains(CoreSlotId.cgyyOrders));
    expect(
      store.cgyyOrders.value.data?.data.content.single.venueName,
      '沙河研讨室 201',
    );
  });

  test('ResourceUpdated 事件精准重读对应 SqliteBacked 槽位并派生更新 courseHub', () async {
    final clock = DateTime.utc(2026, 9, 21, 10, 0);
    final client = FakeBridgeSessionClient();
    client.localCoreData[CoreSlotId.spocAssignments] =
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '2026-2027-1',
            assignments: <SpocAssignmentSummary>[
              SpocAssignmentSummary(
                assignmentId: 'a-2',
                courseId: 'c-1',
                courseName: '计算机网络',
                title: '实验二',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          ),
        );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(mutationSeq: 1));

    await store.onResourceUpdated('spoc', mutationSeq: 2, batchFinal: true);
    expect(store.lastSeenMutationSeq, 2);
    expect(
      store.spocAssignments.value.data?.data.assignments.single.title,
      '实验二',
    );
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
      final cgyySlot = store.dynamicSlot<ReadResult<CgyyOrdersPage>>(cgyyKey);
      final weeksSlot = store.dynamicSlot<ReadResult<List<Week>>>(weeksKey);
      cgyySlot.setPinnedVisible(true);
      weeksSlot.setPinnedVisible(true);

      await store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(cgyyKey);
      await store.refreshDynamicSlot<ReadResult<List<Week>>>(weeksKey);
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
    '空待办 BootstrapSnapshot 启动重验后重算 homeTodos，清业务槽保留 importedSchedule',
    () async {
      final clock = DateTime.utc(2026, 9, 21, 8, 0);
      final client = FakeBridgeSessionClient(accountId: 'todo-user');
      client.onProjectHomeTodos = (req) async {
        final hasSpoc =
            req.spocAssignments?.data?.data.assignments.isNotEmpty == true;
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

      // 当 SPOC 更新并刷新 homeTodos 时，recompute 生成最新待办并保留 importedSchedule 于清理后
      client.remoteCoreData[CoreSlotId.spocAssignments] =
          const ReadResult<SpocAssignments>(
            data: SpocAssignments(
              termCode: '2026-2027-1',
              assignments: <SpocAssignmentSummary>[
                SpocAssignmentSummary(
                  assignmentId: 'a-new',
                  courseId: 'c-1',
                  courseName: '编译原理',
                  title: '新作业',
                  submissionStatus: SpocSubmissionStatus.unsubmitted,
                  submissionStatusText: '未提交',
                ),
              ],
            ),
          );
      await store.refreshCoreSlot(CoreSlotId.homeTodos, forceRefresh: true);
      expect(store.homeTodos.value.data?.single.id, 'spoc:recomputed');

      store.importedSchedule.seed(const <BridgeCourseHubWeek>[
        BridgeCourseHubWeek(
          week: Week(
            startDate: '2026-09-01',
            endDate: '2026-09-07',
            term: '2026-2027-1',
            curWeek: true,
            serialNumber: 1,
            name: '第1周',
          ),
          schedule: WeeklySchedule(
            arrangedList: <CourseClass>[],
            code: '2026-2027-1',
            name: '',
            sectionTimes: <SectionTime>[],
          ),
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
      client.remoteDynamicData[key] =
          const ReadResult<List<JudgeAssignmentSummary>>(
            data: <JudgeAssignmentSummary>[
              JudgeAssignmentSummary(
                courseId: 'jc-1',
                courseName: '希冀课',
                assignmentId: 'ja-1',
                title: '希冀作业 1',
                totalProblems: 1,
                submittedCount: 0,
                submissionStatus: JudgeSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          );
      client.localDynamicData[key] =
          const ReadResult<List<JudgeAssignmentSummary>>(
            data: <JudgeAssignmentSummary>[
              JudgeAssignmentSummary(
                courseId: 'jc-1',
                courseName: '希冀课',
                assignmentId: 'ja-1',
                title: '希冀作业 1',
                totalProblems: 1,
                submittedCount: 0,
                submissionStatus: JudgeSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
              JudgeAssignmentSummary(
                courseId: 'jc-1',
                courseName: '希冀课',
                assignmentId: 'ja-2',
                title: '希冀作业 2',
                totalProblems: 1,
                submittedCount: 0,
                submissionStatus: JudgeSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          );
      final store = ResourceStore(client: client, now: () => clock);
      addTearDown(store.dispose);

      void noop() {}
      final slot = store.dynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(
        key,
      );
      slot.addListener(noop);
      addTearDown(() => slot.removeListener(noop));

      await store.refreshDynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(
        key,
        forceRefresh: true,
      );
      expect(client.fetchedDynamicSlots, [key]);
      client.fetchedDynamicSlots.clear();

      await store.onResourceUpdated('judge', mutationSeq: 9, batchFinal: true);
      expect(
        client.fetchedDynamicSlots,
        isEmpty,
        reason: '扫描器终态事件不得再次触发在线 scanJudge 死循环',
      );
      expect(slot.value.data?.data, hasLength(2));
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
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '2026-2027-1',
            assignments: <SpocAssignmentSummary>[
              SpocAssignmentSummary(
                assignmentId: 's-1',
                courseId: 'c-1',
                courseName: '课',
                title: '首批作业',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          ),
        );
    await store.onResourceUpdated('spoc', mutationSeq: 2, batchFinal: false);
    expect(
      store.spocAssignments.value.data?.data.assignments.single.title,
      '首批作业',
    );
    expect(store.spocAssignments.hasInFlight, isTrue);
    expect(store.spocAssignments.value.isBusy, isTrue);

    gate.complete(
      const ReadResult<SpocAssignments>(
        data: SpocAssignments(
          termCode: '2026-2027-1',
          assignments: <SpocAssignmentSummary>[
            SpocAssignmentSummary(
              assignmentId: 's-1',
              courseId: 'c-1',
              courseName: '课',
              title: '首批作业',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
            SpocAssignmentSummary(
              assignmentId: 's-2',
              courseId: 'c-1',
              courseName: '课',
              title: '第二批作业',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
          ],
        ),
      ),
    );
    await pending;
    expect(store.spocAssignments.value.data?.data.assignments, hasLength(2));
    expect(store.spocAssignments.value.activity, SyncActivity.idle);
  });

  test('P0-5 & P1-1: reloadAllLocalAndMarkDynamicStale 标脏已被清理的缓存槽位', () async {
    final clock = DateTime.utc(2026, 9, 21, 10, 0);
    final client = FakeBridgeSessionClient(accountId: 'local-sync');
    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);

    const oldOrders = ReadResult<CgyyOrdersPage>(
      data: CgyyOrdersPage(
        complete: true,
        content: <CgyyOrder>[
          CgyyOrder(
            id: 1,
            venueName: '旧预约',
            cancelEligibility: ActionEligibility.unknown,
          ),
        ],
        totalElements: 1,
        totalPages: 1,
        size: 20,
        number: 0,
      ),
    );
    store.cgyyOrders.seed(oldOrders, updatedAt: clock, stale: false);
    const dynKey = CgyyOrdersKey(hangzhou: false, page: 1, size: 10);
    final dynSlot = store.dynamicSlot<ReadResult<CgyyOrdersPage>>(dynKey);
    dynSlot.seed(oldOrders, updatedAt: clock, stale: false);

    // 本地缓存为空时，readLocalCoreSlot / readLocalDynamicSlot 均返回 null 并标脏槽位。
    await store.reloadAllLocalAndMarkDynamicStale();
    expect(store.cgyyOrders.value.stale, isTrue);
    expect(dynSlot.value.stale, isTrue);

    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.graduate,
        detectedCampus: CampusArea.hangzhou,
      ),
    );
    store.dispose();
    final next = ResourceStore();
    addTearDown(next.dispose);
    expect(next.accountScopeSnapshot, initialAccountScope);
  });

  test(
    'scheduleToday 与 signinToday 跨校园日历日立即视为过期并随 revalidateStaleVisible 重验一次',
    () async {
      var now = DateTime.utc(2026, 12, 7, 15, 59); // 23:59 CST
      final client = FakeBridgeSessionClient();
      final store = ResourceStore(client: client, now: () => now);
      addTearDown(store.dispose);

      ReadResult<BridgeTodaySchedule> datedSchedule(String title) =>
          ReadResult<BridgeTodaySchedule>(
            data: BridgeTodaySchedule(
              date: '2026-12-07',
              classes: <TodayClass>[TodayClass(bizName: title)],
            ),
            evidence: DataEvidence(
              accountId: 'fixture',
              origin: DataOrigin.online,
              fetchedAt: now,
              complete: true,
              savedForOffline: true,
              scopeDate: '2026-12-07',
            ),
          );
      final signinItems = <SigninClass>[
        const SigninClass(
          courseId: 'c-101',
          courseName: '计算机网络',
          classBeginTime: '08:00',
          classEndTime: '09:35',
          signStatus: 0,
          signinTarget: 'sched-1',
          signinEligibility: ActionEligibility.allowed,
        ),
      ];
      final mappedSignin = ReadResult<List<SigninClass>>(
        data: signinItems,
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'fixture',
          origin: DataOrigin.online,
          fetchedAt: now,
          complete: true,
          savedForOffline: true,
          scopeDate: homeDateKey(homeCampusTime(now)),
        ),
      );

      store.scheduleToday.seed(
        datedSchedule('昨日课程'),
        updatedAt: now,
        stale: false,
      );
      store.signinToday.seed(mappedSignin, updatedAt: now, stale: false);
      store.exams.seed(
        const ReadResult<ExamArrangement>(
          data: ExamArrangement(
            arranged: [Exam(courseName: '期末考试')],
            notArranged: [],
          ),
        ),
        updatedAt: now,
        stale: false,
      );
      store.setHomeVisible(true);

      expect(store.scheduleToday.isStale(now), isFalse);
      expect(store.signinToday.isStale(now), isFalse);
      expect(store.exams.isStale(now), isFalse);

      // 仅过 2 分钟（远小于 staleTime），但已跨过校园午夜 00:00 CST。
      now = DateTime.utc(2026, 12, 7, 16, 1);
      expect(store.scheduleToday.isStale(now), isTrue);
      expect(store.signinToday.isStale(now), isTrue);
      expect(store.exams.isStale(now), isFalse);

      // 无显式 scopeDate 时也按 evidence.fetchedAt 的校园日期跨日失效。
      final signinWithoutScopeDate = ReadResult<List<SigninClass>>(
        data: signinItems,
        resolvedRoute: ConnectionMode.direct,
        evidence: DataEvidence(
          accountId: 'fixture',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime.utc(2026, 12, 7, 15, 59),
          complete: true,
          savedForOffline: true,
        ),
      );
      store.signinToday.seed(
        signinWithoutScopeDate,
        updatedAt: DateTime.utc(2026, 12, 7, 15, 59),
        stale: false,
      );
      expect(store.signinToday.isStale(now), isTrue);

      await store.revalidateStaleVisible();
      expect(
        client.fetchedCoreSlots.where((id) => id == CoreSlotId.scheduleToday),
        hasLength(1),
      );
      expect(
        client.fetchedCoreSlots.where((id) => id == CoreSlotId.signinToday),
        hasLength(1),
      );
      expect(client.fetchedCoreSlots, isNot(contains(CoreSlotId.exams)));
    },
  );

  test('prepareManualRetry 仅在用户主动刷新失败槽位前调用，健康刷新与后台重验不调用', () async {
    final now = DateTime.utc(2026, 9, 21, 9, 0);
    final client = _ManualRetryOrderClient();
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);

    // 健康核心槽位手动刷新不触发 prepareManualRetry
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 0);
    expect(client.resetNetworkRoutingCalls, 0);

    // 让核心槽位进入失败态（issue != null）
    client.onFetchCoreSlot = (_, _, _) =>
        throw const BackendException(UbaaErrorCode.networkError);
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(store.exams.value.issue, isNotNull);
    expect(client.prepareManualRetryCalls, 0);

    // 后台刷新（userInitiated: false）不触发 prepareManualRetry
    client.onFetchCoreSlot = null;
    client.events.clear();
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: false,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 0);

    // 重新制造失败后，用户主动重试应在 fetchCoreSlot 之前调用 prepareManualRetry
    store.exams.recordFailure(
      const UiError(
        code: UbaaErrorCode.networkError,
        title: '连接失败',
        message: '请重试',
        retryable: true,
      ),
    );
    client.events.clear();
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 1);
    expect(client.events, ['prepareManualRetry', 'fetchCore:exams']);

    // partialError 槽位用户主动重试也触发 prepareManualRetry
    store.exams.seed(
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
        partialError: UiError(
          code: UbaaErrorCode.networkError,
          title: '部分失败',
          message: '部分考试未读取',
          retryable: true,
        ),
      ),
      updatedAt: now,
    );
    client.events.clear();
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 2);
    expect(client.events, ['prepareManualRetry', 'fetchCore:exams']);

    // 动态槽位：健康刷新不触发；失败后用户主动刷新在 fetchDynamicSlot 前触发
    const dynKey = ExamArrangementKey('2026-2027-1');
    await store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      dynKey,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 2);

    store
        .dynamicSlot<ReadResult<ExamArrangement>>(dynKey)
        .recordFailure(
          const UiError(
            code: UbaaErrorCode.timeout,
            title: '请求超时',
            message: '请重试',
            retryable: true,
          ),
        );
    client.events.clear();
    await store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      dynKey,
      userInitiated: false,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 2);

    store
        .dynamicSlot<ReadResult<ExamArrangement>>(dynKey)
        .recordFailure(
          const UiError(
            code: UbaaErrorCode.timeout,
            title: '请求超时',
            message: '请重试',
            retryable: true,
          ),
        );
    client.events.clear();
    await store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      dynKey,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 3);
    expect(client.events, ['prepareManualRetry', 'fetchDynamic:$dynKey']);
    expect(client.resetNetworkRoutingCalls, 0);
  });

  test('合并到在途强刷或命中有效 SQLite 缓存时不重复或误调 prepareManualRetry', () async {
    final now = DateTime.utc(2026, 9, 21, 9, 0);
    final client = _ManualRetryOrderClient();
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);

    const networkError = UiError(
      code: UbaaErrorCode.networkError,
      title: '连接失败',
      message: '请重试',
      retryable: true,
    );

    // 核心槽位：存在 partialError 且已在途 forceRefresh 时，后续手动 forceRefresh 合并到在途 Future，不再调用 prepareManualRetry。
    store.exams.seed(
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
        partialError: networkError,
      ),
      updatedAt: now,
    );
    final coreGate = Completer<Object?>();
    client.onFetchCoreSlot = (id, _, _) =>
        id == CoreSlotId.exams ? coreGate.future : Future<Object?>.value(null);
    client.events.clear();

    final firstCore = store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    final coalescedCore = store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 1);
    expect(client.events, ['prepareManualRetry', 'fetchCore:exams']);

    coreGate.complete(
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      ),
    );
    await Future.wait([firstCore, coalescedCore]);
    expect(client.prepareManualRetryCalls, 1);

    // 核心槽位：后台非强刷在途时，用户手动 forceRefresh 真正替换并发起新请求，调用一次 prepareManualRetry。
    store.exams.recordFailure(networkError);
    final bgGate = Completer<Object?>();
    final userGate = Completer<Object?>();
    var coreFetchIndex = 0;
    client.onFetchCoreSlot = (id, _, _) =>
        coreFetchIndex++ == 0 ? bgGate.future : userGate.future;
    client.events.clear();

    final bgLoad = store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: false,
      forceRefresh: false,
    );
    expect(client.prepareManualRetryCalls, 1);

    final userReplace = store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 2);
    expect(client.events, [
      'fetchCore:exams',
      'prepareManualRetry',
      'fetchCore:exams',
    ]);
    bgGate.complete(null);
    userGate.complete(
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      ),
    );
    await Future.wait([bgLoad, userReplace]);
    client.onFetchCoreSlot = null;

    // 动态槽位：已在途 forceRefresh 合并时不重复调用 prepareManualRetry。
    const examDynKey = ExamArrangementKey('2026-2027-1');
    store
        .dynamicSlot<ReadResult<ExamArrangement>>(examDynKey)
        .seed(
          const ReadResult<ExamArrangement>(
            data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
            partialError: networkError,
          ),
          updatedAt: now,
        );
    final dynGate = Completer<Object?>();
    client.onFetchDynamicSlot = (key, _, _) =>
        key == examDynKey ? dynGate.future : Future<Object?>.value(null);
    client.events.clear();

    final firstDyn = store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      examDynKey,
      userInitiated: true,
      forceRefresh: true,
    );
    final coalescedDyn = store.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      examDynKey,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 3);
    expect(client.events, ['prepareManualRetry', 'fetchDynamic:$examDynKey']);
    dynGate.complete(
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
      ),
    );
    await Future.wait([firstDyn, coalescedDyn]);
    client.onFetchDynamicSlot = null;

    // 动态 SQLite 槽位：forceRefresh=false 命中有效本地缓存短路时，不调用 prepareManualRetry 也不发网。
    const weeksKey = ScheduleWeeksKey('2026-2027-1');
    store
        .dynamicSlot<ReadResult<List<Week>>>(weeksKey)
        .recordFailure(networkError);
    client.localDynamicData[weeksKey] = ReadResult<List<Week>>(
      data: const <Week>[],
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.persisted,
        fetchedAt: now,
        complete: true,
        savedForOffline: true,
      ),
    );
    client.events.clear();
    await store.refreshDynamicSlot<ReadResult<List<Week>>>(
      weeksKey,
      userInitiated: true,
      forceRefresh: false,
    );
    expect(client.prepareManualRetryCalls, 3);
    expect(client.events, isEmpty);

    // 动态 SQLite 槽位：本地缓存已过 staleTime 时实际发网，先调用一次 prepareManualRetry。
    const staleWeeksKey = ScheduleWeeksKey('2026-2027-2');
    store
        .dynamicSlot<ReadResult<List<Week>>>(staleWeeksKey)
        .recordFailure(networkError);
    client.localDynamicData[staleWeeksKey] = ReadResult<List<Week>>(
      data: const <Week>[],
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.persisted,
        fetchedAt: now.subtract(const Duration(hours: 5)),
        complete: true,
        savedForOffline: true,
      ),
    );
    client.events.clear();
    await store.refreshDynamicSlot<ReadResult<List<Week>>>(
      staleWeeksKey,
      userInitiated: true,
      forceRefresh: false,
    );
    expect(client.prepareManualRetryCalls, 4);
    expect(client.events, [
      'prepareManualRetry',
      'fetchDynamic:$staleWeeksKey',
    ]);
  });

  test('ResourceSlot.seed(preserveNewer: true) 在途时仅允许回填空白槽位', () async {
    final now = DateTime.utc(2026, 9, 21, 10, 0);
    final cacheTime = now.subtract(const Duration(minutes: 20));
    final emptySlot = ResourceSlot<String>(
      staleTime: const Duration(minutes: 5),
      backing: ResourceBacking.sqliteBacked,
    );
    addTearDown(emptySlot.dispose);

    final emptyGate = Completer<String?>();
    final loading = emptySlot.load(
      fetcher: (_) => emptyGate.future,
      userInitiated: true,
      now: () => now,
    );
    expect(emptySlot.value.activity, SyncActivity.initialLoading);
    expect(emptySlot.value.hasData, isFalse);

    // 空白槽位在非强刷在途期间接受本地回填，切到 silentRevalidating 并标脏。
    emptySlot.seed('cached-value', updatedAt: cacheTime, preserveNewer: true);
    expect(emptySlot.value.data, 'cached-value');
    expect(emptySlot.value.activity, SyncActivity.silentRevalidating);
    expect(emptySlot.value.stale, isTrue);
    expect(emptySlot.value.updatedAt, cacheTime);

    // 一旦已有数据，在途期间（allowDuringInFlight: false）仍忽略 preserveNewer 回填。
    emptySlot.seed('stale-overwrite', updatedAt: now, preserveNewer: true);
    expect(emptySlot.value.data, 'cached-value');

    // 在途请求超时失败后，已回填的缓存与错误同时保留。
    emptyGate.completeError(const BackendException(UbaaErrorCode.timeout));
    await loading;
    expect(emptySlot.value.activity, SyncActivity.idle);
    expect(emptySlot.value.data, 'cached-value');
    expect(emptySlot.value.stale, isTrue);
    expect(emptySlot.value.issue?.code, UbaaErrorCode.timeout);

    // 强刷在途（如 reconcileAfterWrite reset 后）仍拒绝 allowDuringInFlight: false 的本地回填。
    final forcedSlot = ResourceSlot<String>(
      staleTime: const Duration(minutes: 5),
      backing: ResourceBacking.sqliteBacked,
    );
    addTearDown(forcedSlot.dispose);
    final forcedGate = Completer<String?>();
    final forcedLoad = forcedSlot.load(
      fetcher: (_) => forcedGate.future,
      userInitiated: false,
      forceRefresh: true,
      now: () => now,
    );
    expect(forcedSlot.value.activity, SyncActivity.initialLoading);
    forcedSlot.seed(
      'stale-pre-write',
      updatedAt: cacheTime,
      preserveNewer: true,
    );
    expect(forcedSlot.value.hasData, isFalse);
    expect(forcedSlot.value.activity, SyncActivity.initialLoading);
    forcedGate.completeError(const BackendException(UbaaErrorCode.timeout));
    await forcedLoad;
    expect(forcedSlot.value.hasData, isFalse);
    expect(forcedSlot.value.issue?.code, UbaaErrorCode.timeout);
  });

  test('空白核心与动态考试槽位在超时前先回填 SQLite 缓存并保留错误', () async {
    final now = DateTime.utc(2026, 9, 21, 10, 0);
    final cachedAt = now.subtract(const Duration(hours: 1));
    final cachedExams = ReadResult<ExamArrangement>(
      data: const ExamArrangement(
        arranged: <Exam>[Exam(courseName: '高等数学')],
        notArranged: <Exam>[],
      ),
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.persisted,
        fetchedAt: cachedAt,
        complete: true,
        savedForOffline: true,
      ),
    );

    // 1. CoreSlotId.exams: forceRefresh=false 与 userInitiated=true, forceRefresh=true
    for (final (userInitiated, forceRefresh) in const [
      (false, false),
      (true, true),
    ]) {
      final client = _ManualRetryOrderClient()
        ..localCoreData[CoreSlotId.exams] = cachedExams;
      final store = ResourceStore(client: client, now: () => now);
      addTearDown(store.dispose);

      String? seenDuringFetch;
      client.onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.exams) {
          seenDuringFetch =
              store.exams.value.data?.data.arranged.single.courseName;
          throw const BackendException(UbaaErrorCode.timeout);
        }
        return null;
      };

      await store.refreshCoreSlot(
        CoreSlotId.exams,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
      expect(seenDuringFetch, '高等数学');
      expect(store.exams.value.data?.data.arranged.single.courseName, '高等数学');
      expect(store.exams.value.issue?.code, UbaaErrorCode.timeout);
      expect(store.exams.value.stale, isTrue);
    }

    // 2. 动态 ExamArrangementKey(term): userInitiated=true, forceRefresh=true
    const termKey = ExamArrangementKey('2026-2027-1');
    final dynClient = _ManualRetryOrderClient()
      ..localDynamicData[termKey] = cachedExams;
    final dynStore = ResourceStore(client: dynClient, now: () => now);
    addTearDown(dynStore.dispose);

    String? seenDynamicDuringFetch;
    dynClient.onFetchDynamicSlot = (key, _, _) async {
      if (key == termKey) {
        seenDynamicDuringFetch = dynStore
            .dynamicSlot<ReadResult<ExamArrangement>>(termKey)
            .value
            .data
            ?.data
            .arranged
            .single
            .courseName;
        throw const BackendException(UbaaErrorCode.timeout);
      }
      return null;
    };

    await dynStore.refreshDynamicSlot<ReadResult<ExamArrangement>>(
      termKey,
      userInitiated: true,
      forceRefresh: true,
    );
    final dynState = dynStore
        .dynamicSlot<ReadResult<ExamArrangement>>(termKey)
        .value;
    expect(seenDynamicDuringFetch, '高等数学');
    expect(dynState.data?.data.arranged.single.courseName, '高等数学');
    expect(dynState.issue?.code, UbaaErrorCode.timeout);
    expect(dynState.stale, isTrue);
  });

  test('空白失败槽位重试前即使本地回填清空 issue 仍调用 prepareManualRetry', () async {
    final now = DateTime.utc(2026, 9, 21, 10, 0);
    final cachedExams = ReadResult<ExamArrangement>(
      data: const ExamArrangement(
        arranged: <Exam>[Exam(courseName: '线性代数')],
        notArranged: <Exam>[],
      ),
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.persisted,
        fetchedAt: now.subtract(const Duration(minutes: 40)),
        complete: true,
        savedForOffline: true,
      ),
    );
    final client = _ManualRetryOrderClient()
      ..localCoreData[CoreSlotId.exams] = cachedExams
      ..onFetchCoreSlot = (_, _, _) async =>
          throw const BackendException(UbaaErrorCode.timeout);
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);

    store.exams.recordFailure(
      const UiError(
        code: UbaaErrorCode.timeout,
        title: '请求超时',
        message: '请重试',
        retryable: true,
      ),
    );
    client.events.clear();
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.prepareManualRetryCalls, 1);
    expect(client.events, ['prepareManualRetry', 'fetchCore:exams']);
    expect(store.exams.value.data?.data.arranged.single.courseName, '线性代数');
    expect(store.exams.value.issue?.code, UbaaErrorCode.timeout);
  });

  test('reconcileAfterWrite 不会在 reset 后用旧本地缓存回填核心或动态槽位', () async {
    final now = DateTime.utc(2026, 9, 21, 10, 0);
    const staleOrders = ReadResult<CgyyOrdersPage>(
      data: CgyyOrdersPage(
        complete: true,
        content: <CgyyOrder>[],
        totalElements: 0,
        totalPages: 0,
        size: 20,
        number: 0,
      ),
    );
    const dynKey = CgyyOrdersKey();
    final client = _ManualRetryOrderClient()
      ..localCoreData[CoreSlotId.cgyyOrders] = staleOrders
      ..localDynamicData[dynKey] = staleOrders;
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);

    final dynSlot = store.dynamicSlot<ReadResult<CgyyOrdersPage>>(dynKey);
    final release = dynSlot.retainVisibility();
    addTearDown(release);

    bool? coreHadDataDuringFetch;
    bool? dynamicHadDataDuringFetch;
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.cgyyOrders) {
        coreHadDataDuringFetch = store.cgyyOrders.value.hasData;
        throw const BackendException(UbaaErrorCode.timeout);
      }
      return null;
    };
    client.onFetchDynamicSlot = (key, _, _) async {
      if (key == dynKey) {
        dynamicHadDataDuringFetch = dynSlot.value.hasData;
        throw const BackendException(UbaaErrorCode.timeout);
      }
      return null;
    };

    await store.reconcileAfterWrite('cgyy');
    expect(coreHadDataDuringFetch, isFalse);
    expect(dynamicHadDataDuringFetch, isFalse);
    expect(store.cgyyOrders.value.hasData, isFalse);
    expect(dynSlot.value.hasData, isFalse);
  });

  test('不完整 SPOC 本地缓存经 _loadCoreSlot 回填时保留 partialError', () async {
    final now = DateTime.utc(2026, 9, 21, 10, 0);
    const partialIssue = UiError(
      code: UbaaErrorCode.upstreamUnavailable,
      title: '部分更新失败',
      message: '部分课程作业读取失败',
      retryable: true,
    );
    final incompleteSpoc = ReadResult<SpocAssignments>(
      data: const SpocAssignments(
        termCode: '2026-2027-1',
        assignments: <SpocAssignmentSummary>[],
      ),
      evidence: DataEvidence(
        accountId: 'fixture',
        origin: DataOrigin.persisted,
        fetchedAt: now.subtract(const Duration(minutes: 10)),
        complete: false,
        savedForOffline: false,
      ),
      partialError: partialIssue,
    );
    final client = _ManualRetryOrderClient()
      ..localCoreData[CoreSlotId.spocAssignments] = incompleteSpoc;
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);

    UiError? seenPartialErrorDuringFetch;
    client.onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.spocAssignments) {
        seenPartialErrorDuringFetch =
            store.spocAssignments.value.data?.partialError;
        throw const BackendException(UbaaErrorCode.timeout);
      }
      return null;
    };

    await store.refreshCoreSlot(
      CoreSlotId.spocAssignments,
      userInitiated: false,
      forceRefresh: false,
    );
    expect(seenPartialErrorDuringFetch, partialIssue);
    expect(store.spocAssignments.value.data?.partialError, partialIssue);
    expect(store.spocAssignments.value.issue?.code, UbaaErrorCode.timeout);
  });

  test(
    'revalidateStaleVisible(supersedeInFlight: true) 取消卡住在途槽位并丢弃其迟到错误',
    () async {
      final now = DateTime.utc(2026, 9, 21, 8, 0);
      final client = FakeBridgeSessionClient();
      final stuck = Completer<Object?>();
      RequestCancellation? stuckCancellation;
      var coreCalls = 0;
      const dynamicKey = CgyyOrdersKey(page: 1, size: 20);
      final dynamicStuck = Completer<Object?>();
      RequestCancellation? dynamicCancellation;
      var dynamicCalls = 0;

      client.onFetchCoreSlot = (id, _, cancellation) {
        if (id == CoreSlotId.scheduleToday) {
          coreCalls++;
          if (coreCalls == 1) {
            stuckCancellation = cancellation;
            return stuck.future;
          }
          return Future<Object?>.value(
            const ReadResult<BridgeTodaySchedule>(
              data: BridgeTodaySchedule(
                date: '2026-09-21',
                classes: <TodayClass>[TodayClass(bizName: '恢复后课表')],
              ),
            ),
          );
        }
        return Future<Object?>.value(null);
      };
      client.onFetchDynamicSlot = (key, _, cancellation) {
        if (key == dynamicKey) {
          dynamicCalls++;
          if (dynamicCalls == 1) {
            dynamicCancellation = cancellation;
            return dynamicStuck.future;
          }
          return Future<Object?>.value(
            const ReadResult<CgyyOrdersPage>(
              data: CgyyOrdersPage(
                complete: true,
                content: <CgyyOrder>[],
                totalElements: 0,
                totalPages: 0,
                size: 20,
                number: 0,
              ),
            ),
          );
        }
        return Future<Object?>.value(null);
      };

      final store = ResourceStore(client: client, now: () => now);
      addTearDown(store.dispose);
      final dynamicSlot = store.dynamicSlot<ReadResult<CgyyOrdersPage>>(
        dynamicKey,
      );
      store.scheduleToday.setPinnedVisible(true);
      dynamicSlot.setPinnedVisible(true);

      final oldCore = store.refreshCoreSlot(
        CoreSlotId.scheduleToday,
        userInitiated: false,
        forceRefresh: false,
      );
      final oldDynamic = store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(
        dynamicKey,
        userInitiated: false,
        forceRefresh: false,
      );
      await Future<void>.delayed(Duration.zero);
      expect(store.scheduleToday.value.isBusy, isTrue);
      expect(dynamicSlot.value.isBusy, isTrue);

      // 默认 supersedeInFlight: false 不打断在途读取
      await store.revalidateStaleVisible();
      expect(coreCalls, 1);
      expect(dynamicCalls, 1);
      expect(stuckCancellation?.isCancelled, isFalse);
      expect(dynamicCancellation?.isCancelled, isFalse);

      // supersedeInFlight: true 取消旧请求并发起新请求
      final recovery = store.revalidateStaleVisible(supersedeInFlight: true);
      await Future<void>.delayed(Duration.zero);
      expect(stuckCancellation?.isCancelled, isTrue);
      expect(dynamicCancellation?.isCancelled, isTrue);
      expect(coreCalls, 2);
      expect(dynamicCalls, 2);

      // 旧请求的迟到错误被 generation/cancellation 丢弃
      stuck.completeError(const BackendException(UbaaErrorCode.networkError));
      dynamicStuck.completeError(const BackendException(UbaaErrorCode.timeout));
      await Future.wait<void>([oldCore, oldDynamic, recovery]);

      expect(store.scheduleToday.value.issue, isNull);
      expect(
        store.scheduleToday.value.data?.data.classes.single.bizName,
        '恢复后课表',
      );
      expect(dynamicSlot.value.issue, isNull);
      expect(dynamicSlot.value.hasData, isTrue);
      expect(store.scheduleToday.value.isBusy, isFalse);
      expect(dynamicSlot.value.isBusy, isFalse);

      store.scheduleToday.setPinnedVisible(false);
      dynamicSlot.setPinnedVisible(false);
    },
  );
}

final class _ManualRetryOrderClient extends FakeBridgeSessionClient {
  final List<String> events = <String>[];

  @override
  void prepareManualRetry() {
    events.add('prepareManualRetry');
    super.prepareManualRetry();
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) {
    events.add('fetchCore:${id.name}');
    return super.fetchCoreSlot(
      id,
      scopeKey: scopeKey,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    );
  }

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) {
    events.add('fetchDynamic:$key');
    return super.fetchDynamicSlot(
      key,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    );
  }
}

final class _OverlayClient extends FakeBridgeSessionClient {
  bool overlayFailed = false;

  @override
  Future<HomeTodoProjection> projectHomeTodos({
    required HomeTodoRequest request,
  }) async => HomeTodoProjection(
    const [],
    overlayFailure: overlayFailed ? AgendaFailure.busy : null,
  );
}
