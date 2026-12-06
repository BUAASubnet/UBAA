import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/bridge/agenda/backend.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import 'package:ubaa_app/src/bridge/home/agenda.dart';
import 'package:ubaa_app/src/bridge/features/signin/reader.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/controller/fakes.dart';

const alias = '00000000000000000000000000000001';
HomeTodoRequest request({
  Map<FeatureId, FeatureSnapshot> sources = const {},
  String? account,
}) => HomeTodoRequest(
  snapshots: sources,
  accountId: account,
  now: DateTime.parse('2026-03-24T04:00:00Z'),
);
void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  setUp(() {
    api.calls = 0;
    api.values = null;
    api.context = null;
    api.handle = _Handle();
  });
  test('在线投影不等待未完成的日程打开或缓存密钥，打开后才使用覆盖', () async {
    final backend = BridgeAgendaBackend(
      BridgeContext(_Client(), configDirectory: '/synthetic'),
    );
    final opened = backend.openAccount(alias);
    await Future<void>.delayed(Duration.zero);
    await backend.projectHomeTodos(request(account: alias));
    expect(api.calls, 1);
    expect(api.handle.calls, 0);
    api.handle.activation.complete();
    await opened;
    await backend.projectHomeTodos(request(account: alias));
    expect(api.handle.calls, 1);
    await backend.projectHomeTodos(
      request(account: '00000000000000000000000000000002'),
    );
    expect(api.handle.calls, 1);
    expect(api.calls, 2);
  });
  test('首页投影包含近期自建日程与无日期待办，并区分 localKind', () async {
    api.handle.activation.complete();
    api.handle.projectEntries = [_localEntry(), _localUndatedTaskEntry()];
    final backend = BridgeAgendaBackend(
      BridgeContext(_Client(), configDirectory: '/synthetic'),
    );
    await backend.openAccount(alias);

    final result = await backend.projectHomeTodos(request(account: alias));

    expect(result.todos.map((item) => item.title), ['自建复习', '无日期自建待办']);
    expect(result.todos[0].feature, FeatureId.schedule);
    expect(result.todos[0].local, isTrue);
    expect(result.todos[0].localKind, AgendaKind.event);
    expect(result.todos[0].navigation, isNull);
    expect(result.todos[0].color, '#336699');
    expect(result.todos[0].withoutSigninAction().color, '#336699');
    expect(result.todos[1].local, isTrue);
    expect(result.todos[1].localKind, AgendaKind.task);
    expect(result.todos[1].timeLabel, '无日期');
    expect(result.todos[1].withoutSigninAction().localKind, AgendaKind.task);
  });
  test('日程覆盖损坏单独报告，缓存写入失败仍交付已取得学校结果', () async {
    api.handle.activation.complete();
    final backend = BridgeAgendaBackend(
      BridgeContext(_Client(), configDirectory: '/synthetic'),
    );
    await backend.openAccount(alias);
    api.handle.failure = true;
    final snapshot = FeatureSnapshot(
      feature: FeatureId.spoc,
      status: FeatureLoadStatus.success,
      updatedAt: DateTime.parse('2026-03-24T04:00:00Z'),
      evidence: DataEvidence(
        accountId: alias,
        origin: DataOrigin.online,
        fetchedAt: DateTime.parse('2026-03-24T04:00:00Z'),
        complete: true,
        savedForOffline: false,
      ),
      details: const [
        FeatureDetail(
          title: '在线作业',
          presentation: SpocAssignmentPresentation(
            courseId: 'c',
            courseName: '课',
            assignmentId: 'a',
            dueTime: '2026-03-25 12:00',
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未提交',
          ),
        ),
      ],
    );
    final result = await backend.projectHomeTodos(
      request(
        account: alias,
        sources: {
          FeatureId.spoc: snapshot,
          FeatureId.judge: const FeatureSnapshot(
            feature: FeatureId.judge,
            status: FeatureLoadStatus.failure,
          ),
        },
      ),
    );
    expect(result.overlayFailure, isNotNull);
    expect(api.values!.spoc.single.assignmentId, 'a');
    expect(api.values!.judge, isEmpty);
    expect(snapshot.evidence!.savedForOffline, isFalse);
    expect(api.context!.now.rfc3339, '2026-03-24T12:00:00+08:00');
  });
  test('逐组投影拒绝先发后到结果，退出后拒绝迟到错误且不额外读取学校', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    final first = controller.projectHomeTodos(request());
    final second = controller.projectHomeTodos(request());
    final firstCheck = expectLater(
      first,
      throwsA(
        isA<AgendaException>().having(
          (e) => e.failure,
          '旧输入',
          AgendaFailure.superseded,
        ),
      ),
    );
    backend.pending[1].complete(HomeTodoProjection(const []));
    await second;
    backend.pending[0].complete(HomeTodoProjection(const []));
    await firstCheck;
    final last = controller.projectHomeTodos(request());
    final lastCheck = expectLater(
      last,
      throwsA(
        isA<AgendaException>().having(
          (e) => e.failure,
          '退出',
          AgendaFailure.superseded,
        ),
      ),
    );
    await controller.logout();
    backend.pending.last.completeError(
      const AgendaException(AgendaFailure.corrupt),
    );
    await lastCheck;
  });
  test('路线切换撤销在途投影，阳光只使用同路线教学周', () async {
    final backend = _Backend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    final pending = controller.projectHomeTodos(request());
    final checked = expectLater(
      pending,
      throwsA(
        isA<AgendaException>().having(
          (e) => e.failure,
          '旧路线',
          AgendaFailure.superseded,
        ),
      ),
    );
    await controller.setRoutePolicy(RoutePolicy.webvpn);
    backend.pending.single.complete(HomeTodoProjection(const []));
    await checked;
    final ctx = bridgeHomeAgendaContext(
      HomeTodoRequest(
        snapshots: const {
          FeatureId.ygdk: FeatureSnapshot(
            feature: FeatureId.ygdk,
            status: FeatureLoadStatus.success,
            resolvedRoute: ConnectionMode.direct,
          ),
        },
        now: request().now,
        currentWeek: const WeekPresentation(
          requestTerm: 'term',
          responseTerm: 'term',
          number: 11,
          current: true,
          startDate: '2026-03-23',
          endDate: '2026-03-29',
        ),
        currentWeekRoute: ConnectionMode.webvpn,
      ),
    );
    expect(ctx.currentWeek, isNull);
  });
  test('首页页面未指定学期时保留考试真实读取范围', () {
    final values = bridgeHomeAgendaInputs(
      request(
        sources: {
          FeatureId.exam: const FeatureSnapshot(
            feature: FeatureId.exam,
            status: FeatureLoadStatus.success,
            resolvedRoute: ConnectionMode.direct,
            details: [
              FeatureDetail(
                title: '合成考试',
                presentation: ExamPresentation(
                  arranged: true,
                  requestTerm: 'resolved-term',
                  taskId: 't',
                  date: '2026-03-25',
                  startTime: '12:00',
                ),
              ),
            ],
          ),
        },
      ),
    );
    expect(values.exam.single.term, 'resolved-term');
  });

  test('首页待办仅接受各来源已登记的查询', () {
    const sourceViews = {
      FeatureId.bykc: {FeatureQueryView.bykcChosenCourses},
      FeatureId.spoc: {FeatureQueryView.summary},
      FeatureId.judge: {FeatureQueryView.summary},
      FeatureId.cgyy: {FeatureQueryView.cgyyOrders},
      FeatureId.signin: {FeatureQueryView.summary},
      FeatureId.exam: {FeatureQueryView.summary, FeatureQueryView.examArranged},
      FeatureId.ygdk: {FeatureQueryView.summary},
    };
    for (final feature in FeatureId.values) {
      for (final view in FeatureQueryView.values) {
        final snapshot = FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          readContext: FeatureReadContext(
            query: FeatureQuery(view: view),
            requestRevision: 0,
          ),
        );
        expect(
          homeAgendaSource(snapshot),
          sourceViews[feature]?.contains(view) ?? false,
          reason: '${feature.name}/${view.name}',
        );
      }
    }
  });
  test('首页仅在二维码窗口内投影有在线目标的签到课程', () {
    const start = BridgeAgendaTime(
      rfc3339: '2026-03-24T12:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    const timing = BridgeAgendaTiming(
      kind: BridgeAgendaTimingKind.period,
      start: start,
    );
    BridgeAgendaEntry row(int signStatus, {String? statusLabel}) =>
        BridgeAgendaEntry(
          timing: timing,
          sortTime: start,
          soon: false,
          completed: false,
          hidden: false,
          school: BridgeSchoolAgendaItem(
            key: const BridgeSchoolAgendaKey(
              source: 'signin',
              upstreamId: 'course',
            ),
            timing: timing,
            title: '合成课程',
            subtitle: '每日课程',
            statusLabel: statusLabel ?? (signStatus == 1 ? '已签到' : '未签到'),
            upstreamStatus: BridgeAgendaUpstreamStatus(
              feature: BridgeAgendaFeature.signin,
              completed: signStatus == 1,
              signStatus: signStatus,
            ),
            navigation: const BridgeAgendaNavigation(
              feature: BridgeAgendaFeature.signin,
              date: '2026-03-24',
              courseId: 'course',
            ),
            homeTodo: true,
          ),
        );
    FeatureSnapshot snapshot(int signStatus) => FeatureSnapshot(
      feature: FeatureId.signin,
      status: FeatureLoadStatus.success,
      resolvedRoute: ConnectionMode.direct,
      details: [
        FeatureDetail(
          title: '合成课程',
          presentation: SigninPresentation(
            courseId: 'course',
            classBeginTime: '12:00',
            classEndTime: '13:00',
            signStatus: signStatus,
            actionTarget: 'qr-target',
          ),
        ),
      ],
    );
    for (final signStatus in [0, 1]) {
      for (final (time, visible) in [
        ('03:49', false),
        ('03:50', true),
        ('05:00', true),
        ('05:01', false),
      ]) {
        final result = bridgeHomeTodoProjection(
          [row(signStatus)],
          HomeTodoRequest(
            now: DateTime.parse('2026-03-24T$time:00Z'),
            snapshots: {FeatureId.signin: snapshot(signStatus)},
          ),
        );
        expect(
          result.todos.length,
          visible ? 1 : 0,
          reason: '$time，状态 $signStatus',
        );
        if (visible) {
          final todo = result.todos.single;
          expect(todo.signin?.actionTarget, 'qr-target');
          final retained = todo.withoutSigninAction().signin;
          expect(retained?.signStatus, signStatus == 1 ? 1 : null);
          expect(retained?.actionTarget, isNull);
        }
      }
    }
    final stale = snapshot(0).copyWith(status: FeatureLoadStatus.stale);
    final cached = bridgeHomeTodoProjection(
      [row(0, statusLabel: '状态待更新')],
      HomeTodoRequest(
        now: DateTime.parse('2026-03-24T05:00:00Z'),
        snapshots: {FeatureId.signin: stale},
      ),
    ).todos.single;
    expect(cached.statusLabel, '状态待更新');
    expect(cached.signin, isNull);
    expect(cached.signinAction, isNull);
  });

  test('无缓存上课读取跨校园午夜时拒绝结果，不能恢复昨日动作', () async {
    final times = [
      DateTime.parse('2026-03-24T15:59:59Z'),
      DateTime.parse('2026-03-24T16:00:00Z'),
    ];
    await expectLater(
      bridgeLoadSigninHome(
        BridgeContext(_SigninClient()),
        const FeatureQuery(),
        useCache: false,
        currentTime: () => times.removeAt(0),
      ),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          '跨日',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
  });
  test('上课输入保留观察日期，陈旧与离线不能获得 fresh 标签', () {
    final input = bridgeHomeAgendaInputs(
      request(
        sources: {
          FeatureId.signin: FeatureSnapshot(
            feature: FeatureId.signin,
            status: FeatureLoadStatus.stale,
            updatedAt: DateTime.parse('2026-03-23T15:00:00Z'),
            details: const [
              FeatureDetail(
                title: '合成上课',
                presentation: SigninPresentation(
                  courseId: 'course',
                  classBeginTime: '12:00',
                  classEndTime: '13:00',
                  signStatus: 0,
                ),
              ),
            ],
          ),
        },
      ),
    );
    expect(input.signin.single.date, '2026-03-23');
    expect(input.signin.single.fresh, isFalse);
  });
  test('首页 SPOC 待办输入只保留课程名，不传递教师列表', () {
    final input = bridgeHomeAgendaInputs(
      request(
        sources: const {
          FeatureId.spoc: FeatureSnapshot(
            feature: FeatureId.spoc,
            status: FeatureLoadStatus.success,
            details: [
              FeatureDetail(
                title: '合成作业',
                presentation: SpocAssignmentPresentation(
                  assignmentId: 'a-1',
                  courseId: 'c-1',
                  courseName: '合成课程',
                  teacherName: '教师甲,教师乙,教师丙',
                  dueTime: '2026-03-25 12:00',
                  status: AssignmentSubmissionStatus.unsubmitted,
                  statusText: '未提交',
                ),
              ),
            ],
          ),
        },
      ),
    );
    expect(input.spoc.single.courseName, '合成课程');
    expect(input.spoc.single.teacher, isNull);
  });
}

class _Api extends RustLibApi {
  int calls = 0;
  BridgeHomeAgendaInput? values;
  BridgeHomeAgendaContext? context;
  _Handle handle = _Handle();
  @override
  Future<BridgeAgendaStore> crateApiAgendaBridgeAgendaStoreOpen({
    required String configDir,
    required String accountId,
  }) async => handle;
  @override
  Future<List<BridgeAgendaEntry>> crateApiAgendaHomeAgendaProjectHome({
    required BridgeHomeAgendaInput values,
    required BridgeHomeAgendaContext context,
  }) async {
    calls++;
    this.values = values;
    this.context = context;
    return [];
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Handle implements BridgeAgendaStore {
  final activation = Completer<void>();
  int calls = 0;
  bool failure = false;
  List<BridgeAgendaEntry> projectEntries = const [];
  @override
  Future<void> activate() => activation.future;
  @override
  Future<List<BridgeAgendaEntry>> projectHome({
    required BridgeHomeAgendaInput values,
    required BridgeHomeAgendaContext context,
  }) async {
    calls++;
    if (failure)
      throw const BridgeAgendaError(failure: BridgeAgendaFailure.corrupt);
    return projectEntries;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

BridgeAgendaEntry _localUndatedTaskEntry() => BridgeAgendaEntry(
  local: BridgeAgendaOccurrence(
    itemId: 'local-task-id',
    recurrenceId: 'undated',
    content: BridgeAgendaContent(
      kind: BridgeAgendaKind.task,
      title: '无日期自建待办',
      color: '#336699',
      allDay: false,
    ),
    overridden: false,
  ),
  timing: BridgeAgendaTiming(kind: BridgeAgendaTimingKind.undated),
  soon: false,
  completed: false,
  hidden: false,
);

BridgeAgendaEntry _localEntry({bool completed = false}) {
  final start = BridgeAgendaTime(
    rfc3339: '2026-03-25T18:00:00+08:00',
    timezone: 'Asia/Shanghai',
  );
  final end = BridgeAgendaTime(
    rfc3339: '2026-03-25T19:00:00+08:00',
    timezone: 'Asia/Shanghai',
  );
  return BridgeAgendaEntry(
    local: BridgeAgendaOccurrence(
      itemId: 'local-id',
      recurrenceId: start.rfc3339,
      content: BridgeAgendaContent(
        kind: BridgeAgendaKind.event,
        title: '自建复习',
        color: '#336699',
        start: start,
        end: end,
        allDay: false,
      ),
      completedAt: completed ? end : null,
      overridden: false,
    ),
    timing: BridgeAgendaTiming(
      kind: BridgeAgendaTimingKind.period,
      start: start,
      end: end,
    ),
    sortTime: start,
    soon: true,
    completed: completed,
    hidden: false,
  );
}

class _Client implements BridgeClient {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Backend extends FixtureQueryBackend implements HomeTodoBackend {
  _Backend() : super(onQuery: (_, _) => const FeatureResult.empty());
  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;
  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic');
  final pending = <Completer<HomeTodoProjection>>[];
  @override
  Future<HomeTodoProjection> projectHomeTodos(HomeTodoRequest request) {
    final gate = Completer<HomeTodoProjection>();
    pending.add(gate);
    return gate.future;
  }
}

class _SigninClient extends _Client {
  @override
  Future<BridgeRoutedSigninClasses> signinToday() async =>
      const BridgeRoutedSigninClasses(
        data: [],
        route: BridgeRouteDecision(
          policy: BridgeRoutePolicy.direct,
          resolvedRoute: BridgeConnectionMode.direct,
          network: BridgeNetworkState.unknown,
          initialRoute: BridgeConnectionMode.direct,
          usedFallback: false,
        ),
      );
}
