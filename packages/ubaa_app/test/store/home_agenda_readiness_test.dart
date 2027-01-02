import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final class _Agenda implements AgendaBackend {
  bool opened = false;
  @override
  Future<void> openAccount(String accountId) async => opened = true;
  @override
  Future<void> deactivate() async => opened = false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Client extends FakeBridgeSessionClient {
  _Client() {
    fakeAgendaBackend = _Agenda();
  }
  AgendaFailure? failure = AgendaFailure.inactive;
  int projections = 0;
  Completer<HomeTodoProjection>? delayed;

  @override
  Future<HomeTodoProjection> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    projections++;
    if (delayed case final pending?) return pending.future;
    return HomeTodoProjection(const [], overlayFailure: failure);
  }
}

final _cached = HomeTodo(
  id: 'spoc:old',
  feature: FeatureId.spoc,
  title: '缓存作业',
  subtitle: 'SPOC',
  statusLabel: '未提交',
  timeLabel: '今天截止',
  sortTime: DateTime.utc(2026, 12, 8),
);

Future<void> _opened(ResourceStore store, _Client client) async {
  final service = AgendaService(client.agendaBackend!);
  addTearDown(service.dispose);
  await service.openAccount('fixture-user');
  client.failure = null;
  store.agendaService = service;
  await store.recomputeHomeTodosLocal();
}

void main() {
  test('退出在撤销阶段关闭并拒绝日程操作，平台清理完成后再释放槽位与客户端', () async {
    final client = _Client();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final auth = session.current;
    final agenda = auth.agenda!;
    final backend = client.agendaBackend! as _Agenda;
    await agenda.openAccount(auth.account.id);
    expect(backend.opened, isTrue);

    var cleaned = false;
    AppPhase? phaseDuringClear;
    int? logoutCallsDuringClear;
    int? disposeCallsDuringClear;
    bool? storeDisposedDuringClear;
    bool? backendOpenedDuringClear;
    Object? reopenErrorDuringClear;
    session.clearPlatformState = (_, {accountId}) async {
      phaseDuringClear = session.phase.value;
      logoutCallsDuringClear = client.logoutCalls;
      disposeCallsDuringClear = client.disposeCalls;
      storeDisposedDuringClear = auth.store.isDisposed;
      backendOpenedDuringClear = backend.opened;
      try {
        await agenda.openAccount(auth.account.id);
      } on Object catch (error) {
        reopenErrorDuringClear = error;
      }
      cleaned = true;
    };

    await session.logout();
    expect(cleaned, isTrue);
    expect(phaseDuringClear, AppPhase.signingOut);
    expect(logoutCallsDuringClear, 1);
    expect(disposeCallsDuringClear, 1);
    expect(storeDisposedDuringClear, isTrue);
    expect(backendOpenedDuringClear, isFalse);
    expect(reopenErrorDuringClear, isA<AgendaException>());
    expect(backend.opened, isFalse);
    expect(auth.store.isDisposed, isTrue);
    expect(client.disposeCalls, 1);
    expect(session.phase.value, AppPhase.login);
  });

  for (final restart in [false, true]) {
    test('日程打开前其他首页来源照常完成，不误报或提前确认空待办，重启=$restart', () async {
      final client = _Client();
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.setAccountScope(
        const AccountScope(
          campusPreference: CampusPreference.auto,
          academic: StudentKind.undergraduate,
          detectedCampus: CampusArea.beijing,
        ),
      );
      store.seedFromBootstrap(
        sampleBootstrapData(homeTodos: [if (restart) _cached]),
      );
      final issues = <UiError>[];
      store.homeTodos.addListener(() {
        if (store.homeTodos.value.issue case final issue?) issues.add(issue);
      });
      await store.revalidateHomeOnStartup();
      expect(
        client.fetchedCoreSlots,
        containsAll([CoreSlotId.scheduleToday, CoreSlotId.spocAssignments]),
      );
      expect(issues, isEmpty);
      expect(store.homeTodos.value.data, restart ? [_cached] : null);
      expect(
        store.homeTodosReadiness.value,
        restart ? HomeTodosReadiness.cached : HomeTodosReadiness.waiting,
      );
      expect(client.projections, 0);
      await _opened(store, client);
      expect(client.projections, 1);
      expect(store.homeTodos.value.data, isEmpty);
      expect(store.homeTodosReadiness.value, HomeTodosReadiness.settled);
    });
  }

  test('日程打开失败时保留旧缓存，成功重开后再投影，已打开后失效仍报错', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(homeTodos: [_cached]));
    store.agendaService = null;
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue?.retryable, isTrue);
    expect(store.homeTodos.value.data, [_cached]);
    await _opened(store, client);
    expect(store.homeTodos.value.issue, isNull);
    expect(store.homeTodos.value.data, isEmpty);
    client.failure = AgendaFailure.inactive;
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue?.retryable, isTrue);
  });

  test('日程未就绪不抹去引导失败或学校来源错误', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.seedFromBootstrap(
      const BootstrapData(
        homeTodos: [],
        homeOverlayFailure: AgendaFailure.corrupt,
        mutationSeq: 1,
        accountEpoch: 1,
      ),
    );
    final issue = store.homeTodos.value.issue;
    expect(issue?.code, UbaaErrorCode.internalError);
    expect(issue?.kind, UbaaErrorKind.internal);
    expect(issue?.title, '日程数据损坏');
    expect(issue?.retryable, isFalse);
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue, same(issue));
    store.clearBusinessSlots();
    store.spocAssignments.recordFailure(
      const UiError(
        code: UbaaErrorCode.networkError,
        title: '读取失败',
        message: '请重试',
      ),
    );
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.failed);
    expect(store.spocAssignments.value.issue?.code, UbaaErrorCode.networkError);
    expect(store.homeTodos.value.issue, isNull);
  });

  test('清理业务缓存保留本账号日程就绪状态', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await _opened(store, client);
    final agenda = store.agendaService;
    store.clearBusinessSlots();
    await store.recomputeHomeTodosLocal();
    expect(store.agendaService, same(agenda));
    expect(client.projections, 2);
    expect(store.homeTodos.value.data, isEmpty);
  });

  test('切号后不沿用上个账号的日程就绪状态或迟到投影', () async {
    final a = _Client();
    final store = ResourceStore(client: a);
    addTearDown(store.dispose);
    await _opened(store, a);
    final delayed = Completer<HomeTodoProjection>();
    a.delayed = delayed;
    final pending = store.recomputeHomeTodosLocal();
    expect(a.projections, 2);
    final b = _Client();
    store.dispose();
    final next = ResourceStore(client: b, accountId: 'next');
    addTearDown(next.dispose);
    delayed.complete(HomeTodoProjection([_cached]));
    await pending;
    await next.recomputeHomeTodosLocal();
    expect(next.agendaService, isNull);
    expect(next.homeTodos.value.hasData, isFalse);
    expect(next.homeTodos.value.issue, isNull);
    expect(next.homeTodosReadiness.value, HomeTodosReadiness.waiting);
  });

  test('引导快照为空待办但适用来源均已完整观测时直接确认空缓存，未观测或不完整仍等待', () async {
    AgendaSource observed(
      AgendaFeature feature, {
      AgendaCompleteness completeness = AgendaCompleteness.complete,
      bool succeeded = true,
      bool missing = false,
      int unprojectable = 0,
    }) => AgendaSource(
      feature: feature,
      observations: [
        AgendaObservation(
          scope: AgendaCacheScope(
            route: ConnectionMode.direct,
            kind: AgendaCacheKind.spocSelection,
          ),
          fetchedAt: 1790000000,
          lastVerifiedAt: 1790000000,
          lastAttemptAt: 1790000000,
          lastAttemptSucceeded: succeeded,
          completeness: completeness,
        ),
      ],
      missingScopes: missing
          ? [
              AgendaCacheScope(
                route: ConnectionMode.direct,
                kind: AgendaCacheKind.spocSelection,
              ),
            ]
          : const [],
      unprojectableCount: unprojectable,
    );

    AgendaSource unobserved(AgendaFeature feature) => AgendaSource(
      feature: feature,
      observations: const [],
      missingScopes: [
        AgendaCacheScope(
          route: ConnectionMode.direct,
          kind: AgendaCacheKind.spocSelection,
        ),
      ],
      unprojectableCount: 0,
    );

    final allSevenObserved = [
      for (final feature in const [
        AgendaFeature.bykc,
        AgendaFeature.spoc,
        AgendaFeature.judge,
        AgendaFeature.cgyy,
        AgendaFeature.signin,
        AgendaFeature.exam,
        AgendaFeature.ygdk,
      ])
        observed(feature),
    ];

    const currentWeek = Week(
      serialNumber: 12,
      name: '第12周',
      startDate: '2026-12-07',
      endDate: '2026-12-13',
      curWeek: true,
      term: '2026-2027-1',
    );

    // 1. 本科北京账号：缺少当前教学周时保留 waiting；7 个来源与当前周均齐备时首帧即 cached 空待办。
    final missingWeekStore = ResourceStore(client: _Client());
    addTearDown(missingWeekStore.dispose);
    missingWeekStore.setAccountScope(
      const AccountScope(
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
        campusPreference: CampusPreference.auto,
      ),
    );
    missingWeekStore.seedFromBootstrap(
      BootstrapData(
        homeTodos: const [],
        homeSources: allSevenObserved,
        mutationSeq: 1,
        accountEpoch: 1,
        fetchedAt: DateTime.utc(2026, 12, 8),
      ),
    );
    expect(
      missingWeekStore.homeTodosReadiness.value,
      HomeTodosReadiness.waiting,
    );

    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.setAccountScope(
      const AccountScope(
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
        campusPreference: CampusPreference.auto,
      ),
    );
    store.seedFromBootstrap(
      BootstrapData(
        currentWeek: currentWeek,
        homeTodos: const [],
        homeSources: allSevenObserved,
        mutationSeq: 1,
        accountEpoch: 1,
        fetchedAt: DateTime.utc(2026, 12, 8),
      ),
    );
    expect(store.homeTodos.value.data, isEmpty);
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.cached);

    // 日程库未打开前，学校槽位刷完仍维持 cached，不提前宣称 settled；打开后才转为 settled。
    await store.revalidateHomeOnStartup();
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.cached);
    await _opened(store, client);
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.settled);

    // 清缓存后清除引导空缓存确认。
    store.clearBusinessSlots();
    expect(store.homeTodos.value.hasData, isFalse);
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.waiting);

    // 2. 研究生北京账号：仅适用来源（spoc/judge/signin/cgyy）观测完成，
    // 先 seedFromBootstrap 再 setAccountScope 同样识别为 cached 空待办。
    final gradStore = ResourceStore(client: _Client());
    addTearDown(gradStore.dispose);
    gradStore.seedFromBootstrap(
      BootstrapData(
        homeTodos: const [],
        homeSources: [
          observed(AgendaFeature.spoc),
          observed(AgendaFeature.judge),
          observed(AgendaFeature.signin),
          observed(AgendaFeature.cgyy),
          unobserved(AgendaFeature.exam),
          unobserved(AgendaFeature.ygdk),
          unobserved(AgendaFeature.bykc),
        ],
        mutationSeq: 1,
        accountEpoch: 1,
        fetchedAt: DateTime.utc(2026, 12, 8),
      ),
    );
    expect(gradStore.homeTodosReadiness.value, HomeTodosReadiness.waiting);
    gradStore.setAccountScope(
      const AccountScope(
        academic: StudentKind.graduate,
        detectedCampus: CampusArea.beijing,
        campusPreference: CampusPreference.auto,
      ),
    );
    expect(gradStore.homeTodos.value.data, isEmpty);
    expect(gradStore.homeTodosReadiness.value, HomeTodosReadiness.cached);

    // 3. 新账号全无观测，或存在 partial / 失败观测 / missingScopes 时绝不误判为已确认空待办。
    for (final invalidSources in [
      [
        for (final feature in const [
          AgendaFeature.bykc,
          AgendaFeature.spoc,
          AgendaFeature.judge,
          AgendaFeature.cgyy,
          AgendaFeature.signin,
          AgendaFeature.exam,
          AgendaFeature.ygdk,
        ])
          unobserved(feature),
      ],
      [
        ...allSevenObserved.take(6),
        observed(AgendaFeature.ygdk, completeness: AgendaCompleteness.partial),
      ],
      [
        ...allSevenObserved.take(6),
        observed(AgendaFeature.ygdk, succeeded: false),
      ],
      [
        ...allSevenObserved.take(6),
        observed(AgendaFeature.ygdk, missing: true),
      ],
    ]) {
      final freshStore = ResourceStore(client: _Client());
      addTearDown(freshStore.dispose);
      freshStore.setAccountScope(
        const AccountScope(
          academic: StudentKind.undergraduate,
          detectedCampus: CampusArea.beijing,
          campusPreference: CampusPreference.auto,
        ),
      );
      freshStore.seedFromBootstrap(
        BootstrapData(
          homeTodos: const [],
          homeSources: invalidSources,
          mutationSeq: 1,
          accountEpoch: 1,
          fetchedAt: DateTime.utc(2026, 12, 8),
        ),
      );
      expect(freshStore.homeTodos.value.data, isNull);
      expect(freshStore.homeTodosReadiness.value, HomeTodosReadiness.waiting);
    }
  });

  test('本地槽位回填进行中触发外部重算时等待整批提交，绝不拿半回填状态覆盖引导待办', () async {
    final spocGate = Completer<Object?>();
    final client = _PartialHydrationClient(spocGate);
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.setAccountScope(
      const AccountScope(
        academic: StudentKind.undergraduate,
        detectedCampus: CampusArea.beijing,
        campusPreference: CampusPreference.auto,
      ),
      hydrateLocal: false,
    );
    final service = AgendaService(client.agendaBackend!);
    addTearDown(service.dispose);
    await service.openAccount('fixture-user');
    store.agendaService = service;

    final examTodo = HomeTodo(
      id: 'exam:e1',
      feature: FeatureId.exam,
      title: '软件系统分析与设计',
      subtitle: '考试',
      statusLabel: '待考试',
      timeLabel: '明天 15:40',
      sortTime: DateTime.utc(2026, 12, 30, 7, 40),
    );
    store.seedFromBootstrap(
      sampleBootstrapData(homeTodos: [_cached, examTodo]),
    );

    final observedCounts = <int>[];
    store.homeTodos.addListener(() {
      if (store.homeTodos.value.data case final list?) {
        observedCounts.add(list.length);
      }
    });

    final hydration = store.hydrateHomeLocalCache();
    await client.spocReadStarted.future;
    // exams 已先返回，但整批回填尚未结束；外部触发的本地重算不得抢先用仅含 exams 的状态投影。
    final externalRecompute = store.recomputeHomeTodosLocal();
    await Future<void>.delayed(Duration.zero);
    expect(client.projectedRequests, isEmpty);
    expect(store.homeTodos.value.data, hasLength(2));

    spocGate.complete(
      const ReadResult<SpocAssignments>(
        data: SpocAssignments(
          termCode: '2026-2027-1',
          termName: '2026秋',
          assignments: [
            SpocAssignmentSummary(
              assignmentId: 'spoc-1',
              courseId: 'c1',
              title: '实践活动作业',
              courseName: '国家安全',
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
          ],
        ),
      ),
    );
    await Future.wait([hydration, externalRecompute]);

    expect(client.projectedRequests, isNotEmpty);
    expect(
      client.projectedRequests.every(
        (req) =>
            req.exams?.hasData == true && req.spocAssignments?.hasData == true,
      ),
      isTrue,
      reason: '每次投影都必须见到完整提交后的 exams 与 spocAssignments，不得出现残缺中间态',
    );
    expect(observedCounts, everyElement(2));
  });
}

final class _PartialHydrationClient extends FakeBridgeSessionClient {
  _PartialHydrationClient(this._spocGate) {
    fakeAgendaBackend = _Agenda();
  }

  final Completer<Object?> _spocGate;
  final Completer<void> spocReadStarted = Completer<void>();
  final List<HomeTodoRequest> projectedRequests = <HomeTodoRequest>[];

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    if (id == CoreSlotId.exams) {
      return const ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: [Exam(courseName: '软件系统分析与设计', examDate: '2026-12-30')],
          notArranged: [],
        ),
      );
    }
    if (id == CoreSlotId.spocAssignments) {
      if (!spocReadStarted.isCompleted) spocReadStarted.complete();
      return _spocGate.future;
    }
    return null;
  }

  @override
  Future<HomeTodoProjection> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    projectedRequests.add(request);
    return HomeTodoProjection([
      if (request.spocAssignments?.hasData == true) _cached,
      if (request.exams?.hasData == true)
        HomeTodo(
          id: 'exam:e1',
          feature: FeatureId.exam,
          title: '软件系统分析与设计',
          subtitle: '考试',
          statusLabel: '待考试',
          timeLabel: '明天 15:40',
          sortTime: DateTime.utc(2026, 12, 30, 7, 40),
        ),
    ]);
  }
}
