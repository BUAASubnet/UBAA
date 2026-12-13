import 'package:ubaa_app/ubaa_app.dart' show CoreSlotId;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;
import 'package:ubaa_app/src/services/assistant_agenda_host.dart';
import 'package:ubaa_app/src/services/assistant_agenda_tasks.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

CourseHubCourse _course(String key, String teacher) => CourseHubCourse(
  name: '数学',
  key: key,
  teachers: [teacher],
  courseCode: 'A',
  credit: null,
  slots: const [],
  nextClass: null,
  spocCourses: const [],
  judgeLinks: const [],
  assignments: const [],
  exams: const [],
  grades: const [],
);
const _scope = (name: '数学', teacher: '张', code: null);
const _assignment = CourseHubAssignment(
  feature: FeatureId.spoc,
  courseKey: 'local-key',
  courseName: '数学',
  detail: FeatureDetail(
    title: '实验',
    presentation: SpocAssignmentPresentation(
      courseId: '课程',
      courseName: '数学',
      assignmentId: '作业',
      dueTime: '2026-12-22 16:00:00',
      status: AssignmentSubmissionStatus.unsubmitted,
      statusText: '未提交',
    ),
  ),
);

void main() {
  late ResourceStore store;
  bool granted = true;
  late AssistantAgendaTasks tasks;
  final now = DateTime.utc(2026, 12, 13);
  void seed({String term = 'T', bool duplicate = false, bool spoc = true}) {
    store.courseHub.seed(
      CourseHubSnapshot(
        termCode: term,
        courses: [_course('local-key', '张'), _course('other', '李')],
        allAssignments: [_assignment, if (duplicate) _assignment],
        sources: {
          if (spoc)
            CourseHubSource.spocCourses: const CourseHubSourceStatus(
              CourseHubSourceState.ready,
            ),
          CourseHubSource.schedule: const CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
          CourseHubSource.spocAssignments: const CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
        },
      ),
      updatedAt: now,
    );
  }

  setUp(() {
    store = ResourceStore(now: () => now);
    addTearDown(store.dispose);
    store.scheduleTerms.seed(
      FeatureResult.success(
        details: const [
          FeatureDetail(
            title: '学期',
            presentation: TermPresentation(code: 'T', selected: true, index: 0),
          ),
        ],
      ),
      updatedAt: now,
    );
    store.setAccountScope(
      const AccountScope(academic: StudentKind.undergraduate),
    );
    store.scheduleWeeks.seed(
      FeatureResult.success(
        details: const [
          FeatureDetail(
            title: '第1周',
            presentation: WeekPresentation(
              requestTerm: 'T',
              responseTerm: 'T',
              number: 1,
              current: true,
              startDate: '2026-12-07',
              endDate: '2026-12-13',
            ),
          ),
        ],
      ),
      updatedAt: now,
    );
    store.importedSchedule.seed(const [
      CourseHubWeek(startDate: '2026-12-07', endDate: '2026-12-13', slots: []),
    ], updatedAt: now);
    store.spocCourses.seed(const [
      SpocCourse(courseId: 's', name: '数学', teacher: '张', courseCode: 'A'),
    ], updatedAt: now);
    seed();
    granted = true;
    tasks = AssistantAgendaTasks(store, () async => granted, () async => true);
  });
  test('只有课表的快照不能证明同名课程唯一', () async {
    seed(spoc: false);
    expect(await tasks.course(_scope), isNull);
  });
  test('冷启动经许可只补课程所需来源，同名按教师核实，缺周不绑定', () async {
    final client = FakeBridgeSessionClient(accountId: 'student');
    final cold = ResourceStore(client: client, now: () => now);
    addTearDown(cold.dispose);
    cold.setAccountScope(
      const AccountScope(academic: StudentKind.undergraduate),
    );
    client.remoteCoreData[CoreSlotId.scheduleTerms] =
        store.scheduleTerms.value.data;
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = FeatureResult.success(
      details: const [
        FeatureDetail(
          title: '第1周',
          presentation: WeekPresentation(
            requestTerm: 'T',
            responseTerm: 'T',
            number: 1,
            current: true,
            startDate: '2026-12-07',
            endDate: '2026-12-13',
          ),
        ),
        FeatureDetail(
          title: '第2周',
          presentation: WeekPresentation(
            requestTerm: 'T',
            responseTerm: 'T',
            number: 2,
            current: false,
            startDate: '2026-12-14',
            endDate: '2026-12-20',
          ),
        ),
      ],
    );
    const week = CourseHubWeek(
      startDate: '2026-12-07',
      endDate: '2026-12-13',
      slots: [
        FeatureDetail(
          title: '数学',
          presentation: ScheduleCoursePresentation(
            courseCode: 'B',
            dayOfWeek: 1,
            beginTime: '08:00',
            endTime: '09:35',
          ),
        ),
      ],
    );
    client.remoteImportedSchedules['T'] = const [
      week,
      CourseHubWeek(startDate: '2026-12-14', endDate: '2026-12-20', slots: []),
    ];
    client.remoteCoreData[CoreSlotId.spocCourses] = const [
      SpocCourse(courseId: 's', name: '数学', courseCode: 'A', teacher: '张'),
    ];
    final lookup = AssistantAgendaTasks(
      cold,
      () async => granted,
      () async => true,
    );
    granted = false;
    expect(await lookup.course(_scope), isNull);
    expect(client.fetchedCoreSlots, isEmpty);
    granted = true;
    expect(
      await lookup.course((name: '数学', teacher: null, code: null)),
      isNull,
    );
    expect(await lookup.course(_scope), 'code:A');
    expect(client.importedScheduleRequests, ['T']);
    expect(
      client.fetchedCoreSlots,
      unorderedEquals([
        CoreSlotId.scheduleTerms,
        CoreSlotId.scheduleWeeks,
        CoreSlotId.importedSchedule,
        CoreSlotId.spocCourses,
      ]),
    );
    cold.importedSchedule.seed(const [week], updatedAt: now);
    cold.rebuildCourseHubSnapshot();
    expect(lookup.currentCourse('code:A'), isFalse);
    client.remoteImportedSchedules['T'] = const [week];
    expect(await lookup.course(_scope), isNull);
  });
  test('课程源已就绪但汇总仍是同名旧快照时，按完整课表和 SPOC 重新投影', () async {
    final client = FakeBridgeSessionClient(accountId: 'student');
    final data = ResourceStore(client: client, now: () => now);
    addTearDown(data.dispose);
    data.setAccountScope(
      const AccountScope(academic: StudentKind.undergraduate),
    );
    data.scheduleTerms.seed(store.scheduleTerms.value.data!, updatedAt: now);
    data.scheduleWeeks.seed(store.scheduleWeeks.value.data!, updatedAt: now);
    data.importedSchedule.seed(
      store.importedSchedule.value.data!,
      updatedAt: now,
    );
    data.spocCourses.seed(store.spocCourses.value.data!, updatedAt: now);
    data.courseHub.seed(store.courseHub.value.data!, updatedAt: now);
    final lookup = AssistantAgendaTasks(
      data,
      () async => true,
      () async => true,
    );
    expect(await lookup.course(_scope), 'code:A');
    expect(client.fetchedCoreSlots, isEmpty);
  });
  test('课程加载时撤销就停止，不再请求周次、课表或 SPOC', () async {
    final client = FakeBridgeSessionClient(accountId: 'student');
    final data = ResourceStore(client: client, now: () => now);
    addTearDown(data.dispose);
    data.setAccountScope(
      const AccountScope(academic: StudentKind.undergraduate),
    );
    client.onFetchCoreSlot = (id, _, _) async {
      granted = false;
      return store.scheduleTerms.value.data;
    };
    final lookup = AssistantAgendaTasks(
      data,
      () async => true,
      () async => granted,
    );
    expect(await lookup.course(_scope), isNull);
    expect(client.fetchedCoreSlots, [CoreSlotId.scheduleTerms]);
  });
  test('研究生冷启动从 SPOC 取得学期和课程，不请求本科课表', () async {
    final client = FakeBridgeSessionClient(accountId: 'student');
    final data = ResourceStore(client: client, now: () => now);
    addTearDown(data.dispose);
    data.setAccountScope(const AccountScope(academic: StudentKind.graduate));
    client.remoteCoreData[CoreSlotId.spocAssignments] =
        const FeatureResult.success(overview: SpocTermOverview(termCode: 'T'));
    client.remoteCoreData[CoreSlotId.spocCourses] =
        store.spocCourses.value.data;
    final lookup = AssistantAgendaTasks(
      data,
      () async => true,
      () async => true,
    );
    expect(await lookup.course(_scope), 'code:A');
    expect(client.fetchedCoreSlots, [
      CoreSlotId.spocAssignments,
      CoreSlotId.spocCourses,
    ]);
  });
  test('无日期查询限本轮核定课程和标题，返回所有同名无截止待办', () async {
    final backend = _Overlays();
    final service = AgendaService(backend);
    await service.openAccount('a');
    addTearDown(service.dispose);
    final host = AssistantAgendaHost(
      service,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => false,
        onReceipt: (_, _) {},
      ),
      () async => true,
      () {},
      store: store,
      refresh: (current: () => true, authorize: () async => granted),
    );
    const course = BridgeAiAgendaCourse(name: '数学', teacher: '张');
    const find = BridgeAiAgendaRequest(
      action: BridgeAiAgendaAction.find,
      course: course,
      title: '实验',
    );
    expect((await host.call(find)).ids, isEmpty);
    await host.call(
      const BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.resolveCourse,
        course: course,
      ),
    );
    expect((await host.call(find)).ids, ['a', 'b']);
    backend.duplicate = false;
    expect((await host.call(find)).ids, ['a']);
    backend.duplicate = true;
    final reply = await host.call(
      const BridgeAiAgendaRequest(
        action: BridgeAiAgendaAction.apply,
        id: 'a',
        before: BridgeAgendaContent(
          kind: BridgeAgendaKind.task,
          title: '实验',
          courseKey: 'local-key',
          courseName: '数学',
          allDay: false,
        ),
        mark: BridgeAiTaskMark(
          origin: BridgeAiTaskOrigin.local,
          completed: false,
        ),
      ),
    );
    expect(reply.appliedId, isNull);
    expect(backend.writes, 0);
    seed(term: 'T2');
    expect((await host.call(find)).ids, isEmpty);
  });
  test('本地覆盖保留备注和隐藏属性，读回不符不得报成功', () async {
    final backend = _Overlays();
    final service = AgendaService(backend);
    await service.openAccount('account');
    addTearDown(service.dispose);
    final stamp = agendaTime(now);
    expect(
      await tasks.assignment((
        source: FeatureId.spoc,
        title: '实验',
        date: null,
        course: _scope,
      )),
      isTrue,
    );
    backend.old = AgendaOverlay(
      value: AgendaOverlayDraft(
        key: tasks.key!,
        completionOverride: false,
        hidden: true,
        note: '仅本人',
      ),
      updatedAt: stamp,
      locallyModified: false,
    );
    for (final done in [true, false]) {
      expect(await tasks.overlay(service, done, stamp), isTrue);
      expect(backend.old!.value.completedAt != null, done);
      expect(backend.old!.value.completionOverride, isTrue);
      expect(backend.old!.value.hidden, isTrue);
      expect(backend.old!.value.note, '仅本人');
    }
    backend.persist = false;
    expect(await tasks.overlay(service, true, stamp), isFalse);
    expect(backend.writes, 3);
  });
  test('v127 课程键只在本机解析，学校作业仅覆盖一次并通知首页，切号即停止', () async {
    final backend = _Overlays();
    final service = AgendaService(backend);
    await service.openAccount('a');
    addTearDown(service.dispose);
    var current = true;
    var changed = 0;
    final host = AssistantAgendaHost(
      service,
      AiAgendaTurn(
        session: Object(),
        number: 1,
        confirm: (_, _) async => fail('学校作业不能当作普通创建或删除'),
        reviewTask: (item, done, school) async =>
            school && done && item.courseName == '数学' && item.title == '实验',
        onReceipt: (_, _) {},
      ),
      () async => current,
      () => changed++,
      store: store,
      refresh: (current: () => current, authorize: () async => granted),
    );
    const course = BridgeAiAgendaCourse(name: '数学', teacher: '张');
    const request = BridgeAiAgendaRequest(
      action: BridgeAiAgendaAction.resolveCourse,
      course: course,
    );
    granted = false;
    expect((await host.call(request)).courseKey, isNull);
    granted = true;
    expect((await host.call(request)).courseKey, 'local-key');
    Future<BridgeAiAgendaReply> action(BridgeAiAgendaAction type) => host.call(
      BridgeAiAgendaRequest(
        action: type,
        title: '实验',
        course: course,
        mark: const BridgeAiTaskMark(
          origin: BridgeAiTaskOrigin.spoc,
          completed: true,
        ),
      ),
    );
    expect(
      (await action(BridgeAiAgendaAction.resolveAssignment)).assignmentFound,
      isTrue,
    );
    expect((await action(BridgeAiAgendaAction.confirm)).confirmed, isTrue);
    expect((await action(BridgeAiAgendaAction.apply)).overlayVerified, isTrue);
    expect((await action(BridgeAiAgendaAction.apply)).unknown, isTrue);
    current = false;
    expect(
      (await action(BridgeAiAgendaAction.resolveAssignment)).assignmentFound,
      isNull,
    );
    expect(changed, 1);
    expect(backend.writes, 1);
  });
  test('课程重复不猜选，重核教师和当前学期，拒绝校园许可不读取', () async {
    expect(await tasks.course((name: '数学', teacher: null, code: null)), isNull);
    granted = false;
    expect(await tasks.course(_scope), isNull);
    granted = true;
    expect(await tasks.course(_scope), 'local-key');
    expect(tasks.currentCourse('local-key'), isTrue);
    seed(term: 'T2');
    expect(tasks.currentCourse('local-key'), isFalse);
    expect(await tasks.course(_scope), isNull);
  });
  test('学校作业精确限定来源、课程与日期，重名及变更不写', () async {
    Future<bool> find(FeatureId source, String date) => tasks.assignment((
      course: _scope,
      source: source,
      title: '实验',
      date: date,
    ));
    expect(await find(FeatureId.judge, '2026-12-22'), isFalse);
    expect(await find(FeatureId.spoc, '2026-12-21'), isFalse);
    expect(await find(FeatureId.spoc, '2026-12-22'), isTrue);
    expect(tasks.key?.upstreamId, '作业');
    seed(duplicate: true);
    expect(tasks.currentAssignment(), isFalse);
    expect(await find(FeatureId.spoc, '2026-12-22'), isFalse);
  });
}

class _Overlays implements AgendaBackend, AgendaLocalQueryBackend {
  bool duplicate = true;
  @override
  Future<void> complete(
    String id,
    AgendaTime? at,
    bool done,
    AgendaTime now,
  ) async {
    writes++;
  }

  @override
  Future<AgendaQueryResult> queryLocal(AgendaQuery query) async =>
      AgendaQueryResult(
        entries: [
          for (final id in [
            'a',
            if (duplicate) 'b',
            'other',
            'different',
            'dated',
          ])
            AgendaEntry(
              local: AgendaOccurrence(
                itemId: id,
                recurrenceId: id == 'dated' ? '20261213' : 'undated',
                overridden: false,
                content: AgendaContent(
                  kind: AgendaKind.task,
                  title: id == 'different' ? '自习' : '实验',
                  courseKey: id == 'other' ? 'other' : 'local-key',
                  allDay: false,
                ),
              ),
              timing: AgendaTiming(
                kind: id == 'dated'
                    ? AgendaTimingKind.deadline
                    : AgendaTimingKind.undated,
              ),
              soon: false,
              completed: id == 'a',
              hidden: id == 'b',
            ),
        ],
        sources: [],
      );
  AgendaOverlay? old;
  int writes = 0;
  bool persist = true;
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) async => old;
  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) async {
    writes++;
    if (persist) {
      old = AgendaOverlay(value: value, updatedAt: now, locallyModified: true);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不能调用学校提交或个人事项写入');
}
