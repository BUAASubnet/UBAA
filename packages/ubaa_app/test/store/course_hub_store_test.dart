import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('本科生 CourseHub 解析学期与学段并构建课程、6 源状态及希冀关联切换', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient(accountId: 'undergrad-1');
    client.localCoreData[CoreSlotId.scheduleTerms] =
        const ReadResult<List<Term>>(
          data: <Term>[
            Term(
              itemCode: '2026-2027-1',
              itemName: '2026年秋季',
              selected: true,
              itemIndex: 0,
            ),
          ],
        );
    client.remoteCoreData[CoreSlotId.scheduleWeeks] =
        const ReadResult<List<Week>>(
          data: <Week>[
            Week(
              name: '第1周',
              term: '2026-2027-1',
              serialNumber: 1,
              curWeek: true,
              startDate: '2026-09-21',
              endDate: '2026-09-27',
            ),
          ],
        );
    client.remoteCoreData[CoreSlotId.importedSchedule] =
        const <BridgeCourseHubWeek>[
          BridgeCourseHubWeek(
            week: Week(
              startDate: '2026-09-21',
              endDate: '2026-09-27',
              term: '2026-2027-1',
              curWeek: true,
              serialNumber: 1,
              name: '第1周',
            ),
            schedule: WeeklySchedule(
              code: '2026-2027-1',
              name: '',
              sectionTimes: <SectionTime>[],
              arrangedList: <CourseClass>[
                CourseClass(
                  courseName: '编译原理',
                  courseCode: 'B3I001',
                  dayOfWeek: 1,
                  beginTime: '08:00',
                  endTime: '09:35',
                ),
              ],
            ),
          ),
        ];
    client.remoteCoreData[CoreSlotId.spocCourses] = const <SpocCourse>[
      SpocCourse(
        courseId: 'spoc-c1',
        name: '编译原理',
        courseCode: 'B3I001',
        teacher: '王老师',
      ),
    ];
    client.remoteCoreData[CoreSlotId.spocAssignments] =
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '2026-2027-1',
            assignments: <SpocAssignmentSummary>[],
          ),
        );
    client.remoteCoreData[CoreSlotId.judgeSummaries] =
        const ReadResult<List<JudgeAssignmentSummary>>(
          data: <JudgeAssignmentSummary>[
            JudgeAssignmentSummary(
              assignmentId: 'j-1',
              courseId: 'judge-c1',
              courseName: '编译原理',
              title: '词法分析',
              dueTime: '2026-09-25 23:59:00',
              totalProblems: 1,
              submittedCount: 0,
              submissionStatus: JudgeSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
          ],
        );

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.undergraduate,
      ),
    );

    await store.ensureCourseHubLoaded();
    final hub = store.courseHub.value.data!;
    expect(hub.graduate, isFalse);
    expect(hub.termCode, '2026-2027-1');
    expect(hub.termName, '2026年秋季');
    expect(hub.courses.map((c) => c.name), contains('编译原理'));
    expect(hub.sources.keys, containsAll(CourseHubSource.values));
    expect(
      hub.sources[CourseHubSource.schedule]?.state,
      CourseHubSourceState.ready,
    );
    expect(
      hub.sources[CourseHubSource.spocCourses]?.state,
      CourseHubSourceState.ready,
    );
    expect(hub.courses.single.judgeLinks.single.linked, isTrue);

    await store.setCourseHubJudgeLink('code:B3I001', 'judge-c1', false);
    final unlinked = store.courseHub.value.data!;
    expect(unlinked.courses.single.judgeLinks.single.linked, isFalse);
    expect(client.judgeOverridesByTerm['2026-2027-1'], contains('judge-c1'));
  });

  test('研究生 CourseHub 从 spocCourses 聚合课程并将本科专属来源标为 notApplicable', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient(accountId: 'grad-1');
    client.remoteCoreData[CoreSlotId.spocCourses] = const <SpocCourse>[
      SpocCourse(
        courseId: 'spoc-g1',
        name: '高级机器学习',
        courseCode: 'G5I002',
        teacher: '李老师',
      ),
    ];

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.graduate,
      ),
    );

    await store.ensureCourseHubLoaded();
    final hub = store.courseHub.value.data!;
    expect(hub.graduate, isTrue);
    expect(hub.courses.map((c) => c.name), ['高级机器学习']);
    expect(
      hub.sources[CourseHubSource.schedule]?.state,
      CourseHubSourceState.notApplicable,
    );
    expect(
      hub.sources[CourseHubSource.exams]?.state,
      CourseHubSourceState.notApplicable,
    );
    expect(
      hub.sources[CourseHubSource.grades]?.state,
      CourseHubSourceState.notApplicable,
    );
  });

  test('CourseHub 刷新本地日程覆盖状态时同步作业完成标记', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    final client = FakeBridgeSessionClient(accountId: 'undergrad-overlay');
    client.localCoreData[CoreSlotId.spocAssignments] =
        const ReadResult<SpocAssignments>(
          data: SpocAssignments(
            termCode: '2026-2027-1',
            assignments: <SpocAssignmentSummary>[
              SpocAssignmentSummary(
                courseId: 'spoc-c1',
                courseName: '编译原理',
                assignmentId: 's-1',
                title: '词法分析作业',
                dueTime: '2026-09-25 23:59:00',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
            ],
          ),
        );
    client.remoteCoreData[CoreSlotId.spocCourses] = const <SpocCourse>[
      SpocCourse(courseId: 'spoc-c1', name: '编译原理', courseCode: 'B3I001'),
    ];

    final store = ResourceStore(client: client, now: () => clock);
    addTearDown(store.dispose);
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.undergraduate,
      ),
    );

    final agendaService = AgendaService(_OverlayOnlyAgendaBackend());
    addTearDown(agendaService.dispose);
    await agendaService.openAccount('undergrad-overlay');
    final nowTime = AgendaTime(
      rfc3339: '2026-09-21T09:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    await agendaService.setOverlay(
      AgendaOverlayDraft(
        key: SchoolAgendaKey(source: 'spoc', upstreamId: 's-1'),
        completedAt: nowTime,
        completionOverride: true,
        hidden: false,
      ),
      nowTime,
    );
    store.agendaService = agendaService;

    await store.ensureCourseHubLoaded(agendaService: agendaService);
    final hub = store.courseHub.value.data!;
    expect(hub.allAssignments.single.agendaCompleted, isTrue);
  });

  test('CourseHub 手动聚合刷新最多调用一次 prepareManualRetry，且按学段只看参与来源', () async {
    final clock = DateTime.utc(2026, 9, 21, 9, 0);
    const networkError = UiError(
      code: UbaaErrorCode.networkError,
      title: '网络异常',
      message: '请重试',
      retryable: true,
    );

    final undergradClient = _RecordingCourseHubClient(
      accountId: 'undergrad-retry',
    );
    final undergradSession = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => undergradClient,
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'undergrad-retry',
          username: 'undergrad-retry',
        ),
      ),
      now: () => clock,
    );
    addTearDown(undergradSession.dispose);
    await undergradSession.bootstrap(triggerStartupRevalidation: false);
    final store = undergradSession.store;
    store.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.undergraduate,
      ),
    );
    final bindings = HostSessionBindings(
      session: undergradSession,
      now: () => clock,
    );
    addTearDown(bindings.dispose);

    // 多个 CourseHub 参与来源失败时，被动加载不调用 prepareManualRetry。
    store.spocCourses.recordFailure(networkError);
    store.spocAssignments.recordFailure(networkError);
    store.exams.recordFailure(networkError);
    store.grades.seed(
      const ReadResult<GradeData>(
        data: GradeData(termCode: '2026-2027-1', grades: <Grade>[]),
        partialError: networkError,
      ),
      updatedAt: clock,
    );
    await store.ensureCourseHubLoaded(forceRefresh: false);
    expect(undergradClient.prepareManualRetryCalls, 0);

    // 再次制造多源失败，通过 HostSessionBindings.refreshCourseHub() 手动刷新仅调用一次且先于拉取。
    store.spocCourses.recordFailure(networkError);
    store.spocAssignments.recordFailure(networkError);
    store.scheduleTerms.recordFailure(networkError);
    store.exams.recordFailure(networkError);
    undergradClient.events.clear();
    await bindings.refreshCourseHub();
    expect(undergradClient.prepareManualRetryCalls, 1);
    expect(undergradClient.events.first, 'prepareManualRetry');
    expect(
      undergradClient.events.where((e) => e == 'prepareManualRetry'),
      hasLength(1),
    );

    // 全部参与来源恢复健康后再手动刷新不触发 prepareManualRetry。
    await bindings.refreshCourseHub();
    expect(undergradClient.prepareManualRetryCalls, 1);

    // 研究生账号：非参与的本科槽位报错不触发；多个参与槽位报错仅触发一次。
    final gradClient = _RecordingCourseHubClient(accountId: 'grad-retry');
    final gradStore = ResourceStore(client: gradClient, now: () => clock);
    addTearDown(gradStore.dispose);
    gradStore.setAccountScope(
      const AccountScope(
        campusPreference: CampusPreference.auto,
        academic: StudentKind.graduate,
      ),
    );
    gradStore.exams.recordFailure(networkError);
    gradStore.grades.recordFailure(networkError);
    await gradStore.ensureCourseHubLoaded(forceRefresh: true);
    expect(gradClient.prepareManualRetryCalls, 0);

    gradStore.spocCourses.recordFailure(networkError);
    gradStore.spocAssignments.recordFailure(networkError);
    gradStore.judgeSummaries.recordFailure(networkError);
    await gradStore.ensureCourseHubLoaded(forceRefresh: true);
    expect(gradClient.prepareManualRetryCalls, 1);
  });
}

final class _RecordingCourseHubClient extends FakeBridgeSessionClient {
  _RecordingCourseHubClient({super.accountId});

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
}

final class _OverlayOnlyAgendaBackend implements AgendaBackend {
  final Map<(String, String), AgendaOverlay> _overlays = {};

  @override
  Future<void> openAccount(String accountId) async {}

  @override
  Future<void> deactivate() async {}

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async =>
      AgendaQueryResult(entries: const [], sources: const []);

  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) async =>
      _overlays[(key.source, key.upstreamId)];

  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) async {
    _overlays[(value.key.source, value.key.upstreamId)] = AgendaOverlay(
      value: value,
      updatedAt: now,
      locallyModified: true,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
