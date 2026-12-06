import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/contracts/backend.dart' show CampusAccountBackend;
import 'package:ubaa_app/src/contracts/course_hub.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'support/controller/grades.dart';

class _Backend extends FixtureGradesBackend
    implements
        CourseHubBackend,
        SpocFilesBackend,
        SpocFilesService,
        ProgressiveReadBackend,
        ConcurrentReadBackend {
  @override
  SpocFilesService get spocFiles => this;
  @override
  void Function(bool?)? onAcademicIdentity;
  int calls = 0, weekReads = 0;
  bool overridesFail = false, weeksFail = false;
  bool emptyWeeks = false;
  ConnectionMode readRoute = ConnectionMode.direct;
  Completer<List<String>>? overrideRead;
  final assignmentTasks = <FeatureId, _AssignmentTask>{};
  final judgeQueries = <FeatureQuery?>[];
  final writes = <bool>[];
  Completer<void>? saving;
  @override
  Future<void> saveCourseHubLink(
    String account,
    String term,
    String id,
    bool linked,
  ) async {
    writes.add(linked);
    await saving?.future;
  }

  Future<List<SpocCourse>> Function() catalog = () async => const [
    SpocCourse(courseId: 'k', name: '合成课程', courseCode: 'A'),
  ];
  @override
  Future<SpocRead<List<SpocCourse>>> courses() async {
    calls++;
    return (data: await catalog(), route: readRoute);
  }

  @override
  Future<List<CourseHubWeek>> courseHubWeeks(
    String account,
    ConnectionMode route,
    String term,
  ) async {
    weekReads++;
    if (weeksFail) throw StateError('合成排课读取失败');
    if (emptyWeeks) return [];
    return const [
      CourseHubWeek(
        startDate: '2026-09-07',
        endDate: '2026-09-13',
        slots: [
          FeatureDetail(
            title: '合成课程',
            presentation: ScheduleCoursePresentation(
              courseCode: 'A',
              dayOfWeek: 1,
              beginTime: '08:00',
            ),
          ),
        ],
      ),
    ];
  }

  @override
  Future<List<String>> courseHubOverrides(String account, String term) async {
    if (overridesFail) throw StateError('合成读取失败');
    return overrideRead?.future ?? Future.value([]);
  }

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async {
    final task = assignmentTasks[feature];
    if (feature == FeatureId.judge && task != null) judgeQueries.add(query);
    return task;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AssignmentTask implements FeatureReadTask {
  _AssignmentTask(int count)
    : batches = List.generate(count, (_) => Completer<FeatureReadBatch>());

  final List<Completer<FeatureReadBatch>> batches;
  int calls = 0;

  @override
  Future<FeatureReadBatch> next() => batches[calls++].future;

  @override
  void cancel() {
    for (final batch in batches) {
      if (!batch.isCompleted) {
        batch.complete(
          const FeatureReadBatch(FeatureResult.empty(), finished: true),
        );
      }
    }
  }
}

FeatureResult _judgeResult(String title, {required bool complete}) =>
    FeatureResult.success(
      details: [
        FeatureDetail(
          title: title,
          presentation: JudgeAssignmentPresentation(
            courseId: 'judge',
            courseName: '合成课程',
            assignmentId: 'item',
            totalProblems: 1,
            submittedCount: 0,
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未交',
          ),
        ),
      ],
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime.utc(2026, 9, 7),
        complete: complete,
        savedForOffline: true,
      ),
    );

class _Controller extends AppController {
  _Controller(_Backend backend) : super(backend: backend);
  bool readAssignments = false;
  HomeState? fakeHomeState;
  @override
  HomeState get homeState => fakeHomeState ?? super.homeState;
  @override
  String get cacheAccountId => user?.username ?? 'synthetic';
  @override
  Future<void> refreshHome({
    Iterable<FeatureId>? only,
    bool judgeFirstBatch = false,
  }) async {
    expect(only, [FeatureId.spoc, FeatureId.judge]);
    expect(judgeFirstBatch, isTrue);
    if (readAssignments) {
      await super.refreshHome(only: only, judgeFirstBatch: judgeFirstBatch);
    }
  }
}

void main() {
  late _Backend backend;
  late _Controller app;
  late CourseHubController hub;
  void term(String code) => app.internalAgendaSchoolScope = (
    accountId: app.cacheAccountId,
    routeGeneration: app.internalRoutePolicyGeneration,
    term: code,
    route: ConnectionMode.direct,
  );
  Future<void> settle() => Future<void>.delayed(Duration.zero);
  setUp(() {
    backend = _Backend();
    app = _Controller(backend)
      ..internalPhase = AppPhase.home
      ..internalUser = const UserSummary(username: 'synthetic');
    term('term');
    hub = CourseHubController(app);
    addTearDown(() {
      hub.dispose();
      app.dispose();
    });
  });
  test('已知身份忽略空值，同账号路线与缓存代次变化保留，换号清空', () async {
    hub.ensureLoaded();
    backend.onAcademicIdentity!(false);
    backend.onAcademicIdentity!(null);
    expect(hub.value.graduate, false);
    app.internalRoutePolicyGeneration++;
    app.internalNotify();
    expect(hub.value.graduate, false);
    app.internalBusinessCacheEpoch++;
    app.internalNotify();
    expect(hub.value.graduate, false);
    app.internalUser = const UserSummary(username: 'second');
    app.internalNotify();
    expect(hub.value.graduate, isNull);
    await settle();
  });
  test('学期和自动路线就绪不重读目录，自动回落可用', () async {
    app.internalHomeDefaults[FeatureId.spoc] = const FeatureSnapshot(
      feature: FeatureId.spoc,
      resolvedRoute: ConnectionMode.direct,
    );
    backend.readRoute = ConnectionMode.webvpn;
    hub.ensureLoaded();
    await settle();
    expect(hub.value.courses.single.spocCourses.single.courseId, 'k');
    term('next');
    app.internalHomeDefaults[FeatureId.spoc] = const FeatureSnapshot(
      feature: FeatureId.spoc,
      resolvedRoute: ConnectionMode.webvpn,
    );
    app.internalNotify();
    await settle();
    expect(backend.calls, 1);
  });
  test('换号后旧课程目录不能覆盖新账号', () async {
    final first = Completer<List<SpocCourse>>();
    backend.catalog = () => first.future;
    hub.ensureLoaded();
    backend.catalog = () async => const [
      SpocCourse(courseId: 'new', name: '新课程'),
    ];
    app.internalUser = const UserSummary(username: 'second');
    app.internalNotify();
    await settle();
    first.complete(const [SpocCourse(courseId: 'old', name: '旧课程')]);
    await settle();
    expect(hub.value.courses.single.name, '新课程');
  });
  test('刷新期间和排课读取失败后保留旧数据', () async {
    backend.onAcademicIdentity!(false);
    hub.ensureLoaded();
    await settle();
    backend.weeksFail = true;
    final refresh = hub.refresh();
    expect(hub.value.courses.single.slots, hasLength(1));
    await refresh;
    expect(hub.value.courses.single.slots, hasLength(1));
    expect(
      hub.value.sources[CourseHubSource.schedule]?.state,
      CourseHubSourceState.partial,
    );
  });
  for (final cached in [false, true]) {
    test('学习页等待本地、SPOC 和希冀首批，希冀后续继续发布（缓存=$cached）', () async {
      app.readAssignments = true;
      if (cached) {
        final previous = _judgeResult('缓存作业', complete: true);
        app.internalHomeDefaults[FeatureId.judge] = FeatureSnapshot(
          feature: FeatureId.judge,
          status: FeatureLoadStatus.success,
          details: previous.details,
          evidence: previous.evidence,
          resolvedRoute: previous.resolvedRoute,
        );
      }
      backend.onAcademicIdentity!(false);
      hub.ensureLoaded();
      await settle();
      expect(hub.value.courses.single.name, '合成课程');
      final local = backend.overrideRead = Completer<List<String>>();
      final catalog = Completer<List<SpocCourse>>();
      backend.catalog = () => catalog.future;
      final spoc = backend.assignmentTasks[FeatureId.spoc] = _AssignmentTask(2);
      final judge = backend.assignmentTasks[FeatureId.judge] = _AssignmentTask(
        2,
      );
      var completed = false;
      final refresh = hub.refresh().then((_) => completed = true);
      await settle();
      expect(backend.judgeQueries.single!.refreshIndices, isTrue);
      expect(backend.judgeQueries.single!.refreshActiveDetails, isTrue);
      expect(judge.calls, 1);
      expect(spoc.calls, 1);

      void releaseJudgeFirstBatch() {
        judge.batches.first.complete(
          FeatureReadBatch(
            _judgeResult('首批作业', complete: false),
            finished: false,
          ),
        );
      }

      if (!cached) {
        releaseJudgeFirstBatch();
        local.complete([]);
        catalog.complete(const [
          SpocCourse(courseId: 'k', name: '合成课程', courseCode: 'A'),
        ]);
      }
      spoc.batches.first.complete(
        const FeatureReadBatch(FeatureResult.empty(), finished: false),
      );
      await settle();
      expect(completed, isFalse, reason: 'SPOC 必须读取到最后一批');
      spoc.batches.last.complete(
        const FeatureReadBatch(FeatureResult.empty(), finished: true),
      );
      if (cached) {
        await settle();
        expect(completed, isFalse, reason: '旧缓存不能替代新计划的首批');
        releaseJudgeFirstBatch();
        await settle();
        expect(completed, isFalse, reason: '需要等待本地课表与 SPOC 课程');
        local.complete([]);
        await settle();
        expect(completed, isFalse, reason: '需要等待 SPOC 课程');
        catalog.complete(const [
          SpocCourse(courseId: 'k', name: '合成课程', courseCode: 'A'),
        ]);
      }
      await settle();
      expect(judge.calls, 2);
      expect(completed, isTrue);
      await refresh;
      expect(hub.value.allAssignments.single.detail.title, '首批作业');
      expect(
        hub.value.sources[CourseHubSource.judgeAssignments]?.state,
        CourseHubSourceState.loading,
      );

      judge.batches.last.complete(
        FeatureReadBatch(_judgeResult('完整作业', complete: true), finished: true),
      );
      await settle();
      expect(hub.value.allAssignments.single.detail.title, '完整作业');
      expect(
        hub.value.sources[CourseHubSource.judgeAssignments]?.state,
        CourseHubSourceState.ready,
      );
    });
  }
  test('关联写入串行，迟到的覆盖读取不撤销已经保存的开关', () async {
    app.internalHomeDefaults[FeatureId.judge] = FeatureSnapshot(
      feature: FeatureId.judge,
      details: [
        FeatureDetail(
          title: '作业',
          presentation: JudgeAssignmentPresentation(
            courseId: 'judge',
            courseName: '合成课程',
            assignmentId: 'item',
            dueTime: '2026-09-08',
            totalProblems: 1,
            submittedCount: 0,
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未交',
          ),
        ),
      ],
    );
    backend.onAcademicIdentity!(false);
    hub.ensureLoaded();
    await settle();
    final pending = backend.overrideRead = Completer<List<String>>();
    final saving = backend.saving = Completer<void>();
    final refresh = hub.refresh();
    await settle();
    final off = hub.setJudgeLink('code:A', 'judge', false);
    final on = hub.setJudgeLink('code:A', 'judge', true);
    await settle();
    expect(backend.writes, [false]);
    saving.complete();
    await Future.wait([off, on]);
    expect(backend.writes, [false, true]);
    pending.complete(['judge']);
    await refresh;
    expect(hub.value.courses.single.judgeLinks.single.linked, isTrue);
  });
  test('覆盖读取失败时保留上次完整读取的排课', () async {
    backend.onAcademicIdentity!(false);
    hub.ensureLoaded();
    await settle();
    backend
      ..emptyWeeks = true
      ..overridesFail = true;
    await hub.refresh();
    expect(hub.value.courses.single.scheduleLinked, true);
    expect(
      hub.value.sources[CourseHubSource.schedule]?.state,
      CourseHubSourceState.partial,
    );
  });
  test('成绩往年查询和学期列表不能标记本学期已加载', () async {
    hub.ensureLoaded();
    for (final query in [
      const FeatureQuery(term: 'old'),
      const FeatureQuery(view: FeatureQueryView.gradesTerms),
    ]) {
      app.internalSnapshots[FeatureId.grades] = FeatureSnapshot(
        feature: FeatureId.grades,
        status: FeatureLoadStatus.success,
        readContext: FeatureReadContext(query: query, requestRevision: 1),
      );
      app.internalNotify();
      expect(
        hub.value.sources[CourseHubSource.grades]?.state,
        CourseHubSourceState.notLoaded,
      );
    }
    await settle();
  });
  testWidgets('分钟重算无变化时不通知，离页不留下周期定时器', (tester) async {
    hub.ensureLoaded();
    await tester.pump();
    var notifications = 0;
    hub.addListener(() => notifications++);
    await tester.pump(const Duration(minutes: 1));
    expect(notifications, 0);
    hub.leave();
  });
  test('前台恢复立即移除已开始的课次', () async {
    var now = DateTime.utc(2026, 9, 6);
    await withClock(Clock(() => now), () async {
      backend.onAcademicIdentity!(false);
      hub.ensureLoaded();
      await settle();
      expect(hub.value.courses.single.nextClass, isNotNull);
      app.setAppForeground(false);
      now = DateTime.utc(2026, 9, 8);
      app.setAppForeground(true);
      expect(hub.value.courses.single.nextClass, isNull);
      hub.leave();
      hub.ensureLoaded();
      expect(backend.calls, 1);
      hub.leave();
    });
  });
  test('首次需要才读课程，身份确认后加载课表，覆盖失败保留排课与已读成绩', () async {
    final backend = _Backend()..overridesFail = true;
    final app = _Controller(backend)
      ..internalPhase = AppPhase.home
      ..internalUser = const UserSummary(username: 'synthetic')
      ..internalAgendaSchoolScope = (
        accountId: 'synthetic',
        routeGeneration: 0,
        term: 'term',
        route: ConnectionMode.direct,
      );
    app.internalSnapshots[FeatureId.grades] = const FeatureSnapshot(
      feature: FeatureId.grades,
      status: FeatureLoadStatus.success,
      overview: GradesTermOverview(
        requestTerm: 'term',
        termCode: 'term',
        grades: [],
      ),
      details: [
        FeatureDetail(
          title: '成绩',
          presentation: GradePresentation(courseCode: 'A', termCode: 'term'),
        ),
      ],
    );
    final hub = CourseHubController(app);
    addTearDown(() {
      hub.dispose();
      app.dispose();
    });
    expect(backend.calls, 0);
    hub.ensureLoaded();
    await Future<void>.delayed(Duration.zero);
    expect(hub.value.graduate, isNull);
    expect(backend.calls, 1);
    expect(backend.weekReads, 0);
    backend.onAcademicIdentity!(false);
    await Future<void>.delayed(Duration.zero);
    expect(hub.value.courses.single.scheduleLinked, isTrue);
    expect(hub.value.courses.single.grades, hasLength(1));
    backend.catalog = () async => throw const BackendException(
      UbaaErrorCode.upstreamUnavailable,
      kind: UbaaErrorKind.upstream,
      resolvedRoute: ConnectionMode.direct,
    );
    await hub.refresh();
    expect(hub.value.courses.single.spocCourses, hasLength(1));
    final catalogStatus = hub.value.sources[CourseHubSource.spocCourses]!;
    expect(catalogStatus.state, CourseHubSourceState.failed);
    expect(catalogStatus.error?.code, UbaaErrorCode.upstreamUnavailable);
    expect(catalogStatus.error?.kind, UbaaErrorKind.upstream);
    expect(catalogStatus.error?.resolvedRoute, ConnectionMode.direct);
    final pending = Completer<List<SpocCourse>>();
    backend.catalog = () => pending.future;
    final refresh = hub.refresh();
    app.internalPhase = AppPhase.login;
    app.internalNotify();
    pending.complete(const [SpocCourse(courseId: 'old', name: '旧账号课程')]);
    await refresh;
    expect(hub.value.courses, isEmpty);
  });

  test('启动后无需先打开我的或成绩，从门户缓存识别本科身份并关联课表', () async {
    final backend = _IdentityBackend(
      cachedSnapshot: CampusAccountSnapshot(
        identity: PortalIdentity(
          identity: '本科生',
          department: '示例学院',
          fetchedAt: DateTime.utc(2026, 9, 6),
        ),
      ),
    );
    final app = _Controller(backend)
      ..internalNetworkOnline = false
      ..internalPhase = AppPhase.home
      ..internalUser = const UserSummary(username: 'synthetic')
      ..internalAgendaSchoolScope = (
        accountId: 'synthetic',
        routeGeneration: 0,
        term: 'term',
        route: ConnectionMode.direct,
      );
    final hub = CourseHubController(app);
    addTearDown(() {
      hub.dispose();
      app.dispose();
    });
    hub.ensureLoaded();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(backend.cachedCalls, 1);
    expect(backend.identityCalls, 0);
    expect(hub.value.graduate, isFalse);
    expect(backend.weekReads, 1);
    expect(hub.value.courses.single.scheduleLinked, isTrue);
  });

  test('门户缓存无身份时在线回退查一次身份并关联课表', () async {
    final backend = _IdentityBackend(
      cachedSnapshot: const CampusAccountSnapshot(),
      liveIdentity: PortalIdentity(
        identity: '本科生',
        department: '示例学院',
        fetchedAt: DateTime.utc(2026, 9, 6),
      ),
    );
    final app = _Controller(backend)
      ..internalNetworkOnline = true
      ..internalPhase = AppPhase.home
      ..internalUser = const UserSummary(username: 'synthetic')
      ..internalAgendaSchoolScope = (
        accountId: 'synthetic',
        routeGeneration: 0,
        term: 'term',
        route: ConnectionMode.direct,
      );
    final hub = CourseHubController(app);
    addTearDown(() {
      hub.dispose();
      app.dispose();
    });
    hub.ensureLoaded();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(backend.cachedCalls, 1);
    expect(backend.identityCalls, 1);
    expect(hub.value.graduate, isFalse);
    expect(backend.weekReads, 1);
    expect(hub.value.courses.single.scheduleLinked, isTrue);
  });

  test('整学期课表导入保存后刷新本地排课期间保留既有排课，不瞬间退化为未关联', () async {
    backend.onAcademicIdentity!(false);
    hub.ensureLoaded();
    await settle();
    expect(hub.value.courses.single.scheduleLinked, isTrue);

    final pending = backend.overrideRead = Completer<List<String>>();
    app.internalScheduleImportEpoch = app.internalLifecycleEpoch;
    app.internalScheduleImports['term'] = const ScheduleImportState(
      status: ScheduleImportStatus.saved,
    );
    app.internalNotify();

    expect(hub.value.courses.single.scheduleLinked, isTrue);
    pending.complete(const []);
    await settle();
    expect(hub.value.courses.single.scheduleLinked, isTrue);
  });

  test('已确认本科身份但首页仍在解析学期时，课表来源标记为 loading 而非 notLoaded', () async {
    app.internalAgendaSchoolScope = null;
    app.fakeHomeState = HomeState(
      now: DateTime(2026, 9, 7),
      sources: const {},
      busy: true,
      schedule: const HomeScheduleState(
        date: '2026-09-07',
        snapshot: FeatureSnapshot(
          feature: FeatureId.schedule,
          status: FeatureLoadStatus.loading,
        ),
      ),
    );
    backend.onAcademicIdentity!(false);
    hub.ensureLoaded();
    expect(
      hub.value.sources[CourseHubSource.schedule]?.state,
      CourseHubSourceState.loading,
    );
    await settle();
  });

  test('CourseHubController 加载课程关联自建待办并在 notifyAgendaChanged 后自动更新', () async {
    final agendaBackend = _AgendaBackend();
    final agendaApp = _Controller(agendaBackend)
      ..internalPhase = AppPhase.home
      ..internalUser = const UserSummary(username: 'synthetic')
      ..internalLocalAccount = const LocalAccount(
        id: 'synthetic',
        username: 'synthetic',
      );
    agendaApp.internalAgendaSchoolScope = (
      accountId: 'synthetic',
      routeGeneration: agendaApp.internalRoutePolicyGeneration,
      term: 'term',
      route: ConnectionMode.direct,
    );
    await agendaBackend.agenda.openAccount('synthetic');
    final agendaHub = CourseHubController(agendaApp);
    addTearDown(() {
      agendaHub.dispose();
      agendaApp.dispose();
    });

    agendaBackend.entries = [_localTask('t1', '初始待办', courseKey: 'code:A')];
    agendaHub.ensureLoaded();
    await settle();
    await settle();

    expect(
      agendaHub.value.allLocalTodos.map((e) => e.local!.content.title),
      ['初始待办'],
    );
    expect(
      agendaHub.value.courses
          .singleWhere((c) => c.key == 'code:A')
          .localTodos
          .map((e) => e.local!.content.title),
      ['初始待办'],
    );

    agendaBackend.entries = [_localTask('t1', '更新后待办', courseKey: 'code:A')];
    agendaApp.notifyAgendaChanged();
    await settle();
    await settle();

    expect(
      agendaHub.value.allLocalTodos.map((e) => e.local!.content.title),
      ['更新后待办'],
    );
    expect(agendaBackend.queryLocalCalls, 2);
  });
}

AgendaEntry _localTask(String id, String title, {String? courseKey}) =>
    AgendaEntry(
      local: AgendaOccurrence(
        itemId: id,
        recurrenceId: 'undated',
        content: AgendaContent(
          kind: AgendaKind.task,
          title: title,
          courseKey: courseKey,
          courseName: '合成课程',
          allDay: false,
        ),
        overridden: false,
      ),
      timing: AgendaTiming(kind: AgendaTimingKind.undated),
      sortTime: null,
      soon: false,
      completed: false,
      hidden: false,
    );

class _AgendaBackend extends _Backend
    implements AgendaProvider, AgendaBackend, AgendaLocalQueryBackend {
  @override
  late final AgendaService agenda = AgendaService(this);
  int queryLocalCalls = 0;
  List<AgendaEntry> entries = const [];

  @override
  Future<void> openAccount(String accountId) async {}

  @override
  Future<void> deactivate() async {}

  @override
  Future<AgendaQueryResult> queryLocal(AgendaQuery query) async {
    queryLocalCalls++;
    return AgendaQueryResult(entries: entries, sources: const []);
  }

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) => queryLocal(query);
}

class _IdentityBackend extends _Backend
    implements CampusAccountBackend, CampusAccountService {
  _IdentityBackend({required this.cachedSnapshot, this.liveIdentity});

  final CampusAccountSnapshot cachedSnapshot;
  final PortalIdentity? liveIdentity;
  int cachedCalls = 0, identityCalls = 0;

  @override
  CampusAccountService get campusAccount => this;

  @override
  Future<CampusAccountSnapshot> cached() async {
    cachedCalls++;
    return cachedSnapshot;
  }

  @override
  Future<PortalIdentity> identity() async {
    identityCalls++;
    final value = liveIdentity;
    if (value == null) throw StateError('无在线身份');
    return value;
  }

  @override
  Future<CampusMetrics> metrics() => throw UnimplementedError();

  @override
  Future<NetworkUsage> networkUsage() => throw UnimplementedError();
}
