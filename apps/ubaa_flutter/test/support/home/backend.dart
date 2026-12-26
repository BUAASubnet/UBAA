import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

final class HomeTrace {
  final homeQueries = <(FeatureId, FeatureQuery)>[];
  int commitCalls = 0;
}

FakeBridgeAdapter createHomeAdapter({
  String state = 'normal',
  HomeTrace? trace,
}) {
  final log = trace ?? HomeTrace();
  return featureAdapter(
    readScheduleToday: () {
      log.homeQueries.add((FeatureId.schedule, const FeatureQuery()));
      return _homeScheduleToday(state);
    },
    readScheduleTerms: () {
      log.homeQueries.add((
        FeatureId.schedule,
        const FeatureQuery(view: FeatureQueryView.scheduleTerms),
      ));
      return _homeScheduleTerms();
    },
    readScheduleWeeks: (term) {
      log.homeQueries.add((
        FeatureId.schedule,
        FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
      ));
      return _homeScheduleWeeks();
    },
    readScheduleWeek: (term, week) {
      log.homeQueries.add((
        FeatureId.schedule,
        FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: term,
          week: week,
        ),
      ));
      return _homeScheduleWeek(state);
    },
    readYgdkOverview: () {
      log.homeQueries.add((FeatureId.ygdk, const FeatureQuery()));
      return _homeYgdk(state);
    },
    readSigninToday: () {
      log.homeQueries.add((FeatureId.signin, const FeatureQuery()));
      return _homeSignin(state);
    },
    readCgyy: (key) {
      log.homeQueries.add((
        FeatureId.cgyy,
        const FeatureQuery(view: FeatureQueryView.cgyyOrders),
      ));
      if (state == 'partial-error') {
        throw const BackendException(UbaaErrorCode.networkError);
      }
      return _homeCgyy(state);
    },
    readBykcChosen: () {
      log.homeQueries.add((
        FeatureId.bykc,
        const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
      ));
      return _homeBykcChosen(state);
    },
    readBykc: (key) {
      if (key is BykcCourseDetailKey) {
        log.homeQueries.add((
          FeatureId.bykc,
          FeatureQuery(
            view: FeatureQueryView.bykcDetail,
            courseId: '${key.courseId}',
          ),
        ));
        return _homeBykcDetail(state);
      }
      return const ReadResult<BykcCourseCatalogPage>(
        resolvedRoute: ConnectionMode.direct,
        data: BykcCourseCatalogPage(
          complete: true,
          content: <BykcCourseCatalogItem>[],
          totalElements: 0,
          totalPages: 0,
          size: 8,
          number: 1,
        ),
        pagination: PageInfo(
          page: 1,
          size: 8,
          total: 0,
          totalPages: 0,
          hasMore: false,
        ),
      );
    },
    readExams: (term) {
      log.homeQueries.add((FeatureId.exam, FeatureQuery(term: term)));
      return _homeExams(state, term: term);
    },
    readSpocAssignments: () {
      log.homeQueries.add((FeatureId.spoc, const FeatureQuery()));
      return _homeSpoc(state);
    },
    readSpocDetail: (id) {
      log.homeQueries.add((
        FeatureId.spoc,
        FeatureQuery(view: FeatureQueryView.spocDetail, assignmentId: id),
      ));
      return _homeSpocDetail(state, id);
    },
    readJudgeSummaries: (includeExpired) {
      log.homeQueries.add((
        FeatureId.judge,
        FeatureQuery(includeExpired: includeExpired),
      ));
      return _homeJudge(state);
    },
    readJudgeDetail: (courseId, assignmentId) {
      log.homeQueries.add((
        FeatureId.judge,
        FeatureQuery(
          view: FeatureQueryView.judgeDetail,
          courseId: courseId,
          assignmentId: assignmentId,
        ),
      ));
      return _homeJudgeDetail(state, courseId, assignmentId);
    },
    homeTodos: () async {
      final request = HomeTodoRequest(
        spocAssignments: SlotState<ReadResult<SpocAssignments>>(
          data: _homeSpoc(state),
        ),
        judgeSummaries: SlotState<ReadResult<List<JudgeAssignmentSummary>>>(
          data: _homeJudge(state),
        ),
        ygdk: SlotState<ReadResult<YgdkOverview>>(data: _homeYgdk(state)),
        signinToday: SlotState<ReadResult<List<SigninClass>>>(
          data: _homeSignin(state),
        ),
        cgyyOrders: SlotState<ReadResult<CgyyOrdersPage>>(
          data: _homeCgyy(state),
        ),
        bykcChosen: SlotState<ReadResult<List<BykcChosenCourse>>>(
          data: _homeBykcChosen(state),
        ),
        exams: SlotState<ReadResult<ExamArrangement>>(data: _homeExams(state)),
        now: DateTime.now(),
        currentWeek: const Week(
          term: 'synthetic-term',
          serialNumber: 12,
          curWeek: true,
          startDate: '2026-03-23',
          endDate: '2026-03-29',
          name: '第 12 周',
        ),
        reminder: const YgdkReminderSettings(enabled: true),
      );

      final projected = await homeTodoFixture(request);
      final value = <HomeTodo>[
        ...projected.todos,
        if (request.currentWeek != null && request.reminder.enabled)
          HomeTodo(
            id: 'synthetic-ygdk',
            feature: FeatureId.ygdk,
            title: '本周阳光打卡未达标',
            subtitle: '合成阳光进度',
            statusLabel: '待打卡',
            timeLabel: '合成截止',
            sortTime: request.now,
            navigation: const FeatureReadNavigation(
              feature: FeatureId.ygdk,
              query: FeatureQuery(),
            ),
          ),
      ];
      const preview = [
        FeatureId.signin,
        FeatureId.ygdk,
        FeatureId.spoc,
        FeatureId.bykc,
      ];
      return [
        for (final feature in preview)
          ...value.where((t) => t.feature == feature),
        ...value.where((t) => !preview.contains(t.feature)),
      ];
    },
    configure: (client) {
      client.onWrite = (operation) async {
        log.commitCalls++;
        throw StateError('首页预览不允许提交写入');
      };
    },
  );
}

ReadResult<BridgeTodaySchedule> _homeScheduleToday(String state) {
  final today = homeDateKey(homeCampusTime(DateTime.now()));
  if (state == 'empty') {
    return ReadResult<BridgeTodaySchedule>(
      resolvedRoute: ConnectionMode.direct,
      data: BridgeTodaySchedule(classes: const <TodayClass>[], date: today),
    );
  }
  return ReadResult<BridgeTodaySchedule>(
    resolvedRoute: ConnectionMode.direct,
    data: BridgeTodaySchedule(
      date: today,
      classes: const <TodayClass>[
        TodayClass(
          bizName: '合成下午课程',
          shortName: '合成课',
          time: '14:00-15:30',
          place: '合成教室B',
        ),
        TodayClass(
          bizName: '合成上午课程',
          shortName: '合成课',
          time: '08:00-09:30',
          place: '合成教室A',
        ),
      ],
    ),
  );
}

ReadResult<List<Term>> _homeScheduleTerms() => const ReadResult<List<Term>>(
  resolvedRoute: ConnectionMode.direct,
  data: <Term>[
    Term(
      itemCode: 'synthetic-term',
      itemName: '合成当前学期',
      selected: true,
      itemIndex: 1,
    ),
  ],
);

ReadResult<List<Week>> _homeScheduleWeeks() {
  final now = homeCampusTime(DateTime.now());
  final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
  return ReadResult<List<Week>>(
    resolvedRoute: ConnectionMode.direct,
    data: <Week>[
      for (final offset in [0, 7])
        Week(
          term: 'synthetic-term',
          serialNumber: offset == 0 ? 12 : 13,
          curWeek: offset == 0,
          startDate: homeDateKey(monday.add(Duration(days: offset))),
          endDate: homeDateKey(monday.add(Duration(days: offset + 6))),
          name: '合成教学周',
        ),
    ],
  );
}

ReadResult<WeeklySchedule> _homeScheduleWeek(String state) {
  if (state == 'empty') {
    return const ReadResult<WeeklySchedule>(
      resolvedRoute: ConnectionMode.direct,
      data: WeeklySchedule(
        arrangedList: <CourseClass>[],
        code: '',
        name: '',
        sectionTimes: <SectionTime>[],
      ),
    );
  }
  return ReadResult<WeeklySchedule>(
    resolvedRoute: ConnectionMode.direct,
    data: WeeklySchedule(
      code: 'synthetic-term',
      name: '',
      sectionTimes: const <SectionTime>[],
      arrangedList: <CourseClass>[
        for (final day in [1, 2, 3, 4, 5, 6, 7]) ...[
          CourseClass(
            courseCode: 'morning-$day',
            courseName: '合成上午课程',
            dayOfWeek: day,
            beginTime: '08:00',
            endTime: '09:30',
            placeName: '合成教室A',
          ),
          CourseClass(
            courseCode: 'afternoon-$day',
            courseName: '合成下午课程',
            dayOfWeek: day,
            beginTime: '14:00',
            endTime: '15:30',
            placeName: '合成教室B',
          ),
        ],
      ],
    ),
  );
}

ReadResult<SpocAssignments> _homeSpoc(String state) {
  if (state == 'empty') {
    return const ReadResult<SpocAssignments>(
      resolvedRoute: ConnectionMode.direct,
      data: SpocAssignments(
        termCode: 'synthetic-term',
        assignments: <SpocAssignmentSummary>[],
      ),
    );
  }
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  final assignments = state == 'many'
      ? [
          for (var i = 1; i <= 42; i++)
            SpocAssignmentSummary(
              assignmentId: 'many-$i',
              courseId: 'many-c',
              courseName: '合成课程',
              title: '合成待办 $i',
              dueTime: time(180 + i),
              submissionStatus: SpocSubmissionStatus.unsubmitted,
              submissionStatusText: '未提交',
            ),
        ]
      : [
          SpocAssignmentSummary(
            assignmentId: 'spoc-a',
            courseId: 'spoc-c',
            courseName: '合成SPOC课',
            title: title('合成SPOC待办'),
            dueTime: time(180),
            submissionStatus: SpocSubmissionStatus.unsubmitted,
            submissionStatusText: '未提交',
          ),
        ];
  return ReadResult<SpocAssignments>(
    resolvedRoute: ConnectionMode.direct,
    data: SpocAssignments(termCode: 'synthetic-term', assignments: assignments),
  );
}

ReadResult<SpocAssignmentDetail> _homeSpocDetail(String state, String id) {
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<SpocAssignmentDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: SpocAssignmentDetail(
      assignmentId: id,
      courseId: 'spoc-c',
      courseName: '合成SPOC课',
      title: title('合成SPOC待办'),
      dueTime: time(180),
      submissionStatus: SpocSubmissionStatus.unsubmitted,
      submissionStatusText: '未提交',
      submitModes: const <String>[],
      allowedExtensions: const <String>[],
      isGroupAssignment: false,
    ),
  );
}

ReadResult<List<JudgeAssignmentSummary>> _homeJudge(String state) {
  if (state == 'empty') {
    return const ReadResult<List<JudgeAssignmentSummary>>(
      resolvedRoute: ConnectionMode.direct,
      data: <JudgeAssignmentSummary>[],
    );
  }
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<List<JudgeAssignmentSummary>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      JudgeAssignmentSummary(
        courseId: 'judge-c',
        courseName: '合成希冀课',
        assignmentId: 'judge-a',
        title: title('合成希冀待办'),
        dueTime: time(120),
        totalProblems: 2,
        submittedCount: 1,
        submissionStatus: JudgeSubmissionStatus.partial,
        submissionStatusText: '部分完成',
      ),
    ],
  );
}

ReadResult<JudgeAssignmentDetail> _homeJudgeDetail(
  String state,
  String courseId,
  String assignmentId,
) {
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<JudgeAssignmentDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: JudgeAssignmentDetail(
      courseId: courseId,
      courseName: '合成希冀课',
      assignmentId: assignmentId,
      title: title('合成希冀待办'),
      dueTime: time(120),
      totalProblems: 2,
      submittedCount: 1,
      submissionStatus: JudgeSubmissionStatus.partial,
      submissionStatusText: '部分完成',
      problems: const <JudgeProblem>[],
    ),
  );
}

ReadResult<List<SigninClass>> _homeSignin(String state) {
  if (state == 'empty') {
    return const ReadResult<List<SigninClass>>(
      data: <SigninClass>[],
      resolvedRoute: ConnectionMode.direct,
    );
  }
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<List<SigninClass>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      SigninClass(
        courseId: 'signin-c',
        courseName: '合成上课待办',
        signinTarget: 'signin-target',
        classBeginTime: time(5),
        classEndTime: time(65),
        signStatus: 0,
        signinEligibility: ActionEligibility.allowed,
      ),
    ],
  );
}

ReadResult<YgdkOverview> _homeYgdk(String state) =>
    const ReadResult<YgdkOverview>(
      resolvedRoute: ConnectionMode.direct,
      data: YgdkOverview(
        complete: true,
        retainedCounts: false,
        summary: YgdkTermSummary(
          termCount: 15,
          termCountUnobserved: false,
          weekCount: 3,
        ),
        classifyId: 3,
        classifyName: '合成体育',
        defaultItemId: 7,
        defaultItemName: '合成项目',
        items: <YgdkItem>[],
      ),
    );

ReadResult<CgyyOrdersPage> _homeCgyy(String state) {
  if (state == 'empty') {
    return const ReadResult<CgyyOrdersPage>(
      resolvedRoute: ConnectionMode.direct,
      data: CgyyOrdersPage(
        complete: true,
        content: <CgyyOrder>[],
        totalElements: 0,
        totalPages: 0,
        size: 20,
        number: 0,
      ),
      pagination: PageInfo(page: 1, size: 20, total: 0),
    );
  }
  final suffix = state == 'long' ? '——跨学科探索与实践课程长名称测试显示效果' : '';
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<CgyyOrdersPage>(
    resolvedRoute: ConnectionMode.direct,
    data: CgyyOrdersPage(
      complete: true,
      content: [
        CgyyOrder(
          id: 30,
          venueName: '合成研讨室待办$suffix',
          reservationStartDate: time(240),
          reservationEndDate: time(300),
          orderStatus: 1,
          checkStatus: 2,
          cancelEligibility: ActionEligibility.unknown,
        ),
      ],
      totalElements: 1,
      totalPages: 1,
      size: 20,
      number: 0,
    ),
    pagination: const PageInfo(page: 1, size: 20, total: 1, totalPages: 1),
  );
}

ReadResult<List<BykcChosenCourse>> _homeBykcChosen(String state) {
  if (state == 'empty') {
    return const ReadResult<List<BykcChosenCourse>>(
      resolvedRoute: ConnectionMode.direct,
      data: <BykcChosenCourse>[],
    );
  }
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<List<BykcChosenCourse>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      BykcChosenCourse(
        id: 10,
        courseId: 20,
        courseName: title('合成博雅待办'),
        courseStartDate: time(60),
        courseEndDate: time(120),
        signEligibility: ActionEligibility.unknown,
        signOutEligibility: ActionEligibility.unknown,
        deselectEligibility: ActionEligibility.unknown,
      ),
    ],
  );
}

ReadResult<BykcCourseFullDetail> _homeBykcDetail(String state) {
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  return ReadResult<BykcCourseFullDetail>(
    resolvedRoute: ConnectionMode.direct,
    data: BykcCourseFullDetail(
      course: BykcCourseCatalogItem(
        course: BykcCourse(
          id: 20,
          courseName: title('合成博雅待办'),
          status: BykcCourseStatus.selected,
          selected: true,
          courseStartDate: time(60),
          courseEndDate: time(120),
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.unknown,
        ),
        audienceCampuses: const <String>[],
        hasSignPoints: false,
      ),
      audienceColleges: const <String>[],
      audienceTerms: const <String>[],
      audienceGroups: const <String>[],
    ),
  );
}

ReadResult<ExamArrangement> _homeExams(String state, {String? term}) {
  if (state == 'empty') {
    return const ReadResult<ExamArrangement>(
      resolvedRoute: ConnectionMode.direct,
      data: ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[]),
    );
  }
  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  final start = time(90), end = time(150);
  return ReadResult<ExamArrangement>(
    resolvedRoute: ConnectionMode.direct,
    evidence: DataEvidence(
      accountId: 'fixture-user',
      origin: DataOrigin.online,
      fetchedAt: DateTime.now(),
      complete: true,
      savedForOffline: false,
      scopeTerm: term ?? 'synthetic-term',
    ),
    data: ExamArrangement(
      arranged: [
        Exam(
          courseName: title('合成考试待办'),
          examDate: start.substring(0, 10),
          startTime: start.substring(11),
          endTime: end.substring(11),
          examPlace: '合成考场',
          examSeatNo: '12',
          taskId: 'synthetic-exam',
        ),
      ],
      notArranged: const <Exam>[],
    ),
  );
}
