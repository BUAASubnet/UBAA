import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  const term = '2026-2027-1';
  const name = '数学（上）';
  const catalog = [
    SpocCourse(courseId: 'k1', name: name, courseCode: 'A'),
    SpocCourse(courseId: 'k2', name: name, courseCode: 'A'),
    SpocCourse(courseId: 'k3', name: '单列'),
  ];
  FeatureDetail slot(String code, int day) => FeatureDetail(
    title: code == 'A' ? name : '物理',
    presentation: ScheduleCoursePresentation(
      courseCode: code,
      dayOfWeek: day,
      beginSection: 1,
      endSection: 2,
      beginTime: '08:00',
      endTime: '09:35',
      place: '一教',
    ),
  );
  FeatureDetail spoc(String id) => FeatureDetail(
    title: '练习',
    presentation: SpocAssignmentPresentation(
      courseId: id,
      courseName: name,
      assignmentId: 's$id',
      status: AssignmentSubmissionStatus.unknown,
      statusText: '未知',
    ),
  );
  FeatureDetail judge(String id, String start, String due) => FeatureDetail(
    title: '练习',
    presentation: JudgeAssignmentPresentation(
      courseId: id,
      courseName: ' 数 学 (上) ',
      assignmentId: 'j$id',
      startTime: start,
      dueTime: due,
      totalProblems: 1,
      submittedCount: 0,
      status: AssignmentSubmissionStatus.unknown,
      statusText: '未知',
    ),
  );
  CourseHubSnapshot build({
    bool? graduate = false,
    String? semester = term,
    bool imported = true,
    bool ambiguous = false,
    Set<String> overrides = const {},
  }) => buildCourseHub(
    termCode: semester,
    graduate: graduate,
    now: DateTime.parse('2026-09-07T10:00:00+08:00'),
    schedule: CourseHubScheduleData(
      weeks: imported
          ? [
              for (final day in [7, 14])
                CourseHubWeek(
                  startDate: '2026-09-$day'.replaceFirst('-7', '-07'),
                  endDate: '2026-09-${day + 6}',
                  slots: [slot('B', 3), slot('A', 1)],
                ),
            ]
          : [],
      overrides: overrides,
    ),
    data: CourseHubSourceData(
      spocCourses: [
        ...catalog,
        if (ambiguous) const SpocCourse(courseId: 'k4', name: name),
      ],
      spocAssignments: [spoc('k2'), spoc('missing')],
      judgeAssignments: [
        judge('first', '2026-09-06T16:00:00Z', ''),
        judge('last', '', '2026-09-20 23:59:59'),
        judge('span', '2026-09-01', '2026-09-21'),
        judge('old', '', '2025-09-15'),
      ],
      exams: [
        for (final code in [term, 'old'])
          FeatureDetail(
            title: '考试',
            presentation: ExamPresentation(
              arranged: true,
              courseNo: 'A',
              requestTerm: code,
            ),
          ),
      ],
      grades: [
        for (final code in [term, 'old'])
          FeatureDetail(
            title: '成绩',
            presentation: GradePresentation(courseCode: 'A', termCode: code),
          ),
      ],
      statuses: const {
        CourseHubSource.grades: CourseHubSourceStatus(
          CourseHubSourceState.failed,
        ),
      },
    ),
  );

  test('同代码合并、顺序稳定、排课跨周去重，摘要全部保留且按学期归属', () {
    final hub = build();
    expect(hub.courses.map((course) => course.key), [
      'code:A',
      'code:B',
      'kcid:k3',
    ]);
    final course = hub.courses.first;
    expect(course.spocCourses.length, 2);
    expect(course.slots.length, 1);
    expect(
      course.nextClass!.start,
      DateTime.parse('2026-09-14T08:00:00+08:00'),
    );
    expect(course.assignments.length, 3);
    expect(hub.allAssignments.map((item) => item.courseName), [
      name,
      null,
      name,
      name,
      null,
      null,
    ]);
    expect(course.grades.length, 1);
    expect(course.exams.length, 1);
    expect(
      hub.sources[CourseHubSource.grades]!.state,
      CourseHubSourceState.failed,
    );
  });
  test('身份未知不使用课表和希冀匹配，仍保留两源摘要', () {
    final hub = buildCourseHub(
      graduate: null,
      termCode: term,
      now: DateTime.utc(2026, 9, 7),
      schedule: CourseHubScheduleData(
        weeks: [
          CourseHubWeek(
            startDate: '2026-09-07',
            endDate: '2026-09-13',
            slots: [slot('B', 1)],
          ),
        ],
      ),
      data: CourseHubSourceData(
        spocCourses: catalog,
        judgeAssignments: [judge('j', '', '2026-09-09')],
        spocAssignments: [spoc('k1')],
      ),
    );
    expect(hub.graduate, isNull);
    expect(hub.courses.expand((course) => course.slots), isEmpty);
    expect(hub.allAssignments.map((item) => item.courseKey), ['code:A', null]);
  });
  test('研究生与身份未知时不跨系统合并考试和成绩', () {
    for (final graduate in [true, null]) {
      final course = build(
        graduate: graduate,
      ).courses.singleWhere((course) => course.key == 'code:A');
      expect(course.exams, isEmpty);
      expect(course.grades, isEmpty);
    }
  });
  CourseHubCourse laboratory(int weekday) => buildCourseHub(
    termCode: term,
    graduate: false,
    now: DateTime.utc(2026, 9, 1),
    schedule: CourseHubScheduleData(
      weeks: [
        CourseHubWeek(
          startDate: '2026-09-02',
          endDate: '2026-09-06',
          slots: [
            for (final label in ['前半学期/甲', ' 后半学期/乙 ', '后半学期/乙'])
              FeatureDetail(
                title: name,
                presentation: ScheduleCoursePresentation(
                  courseCode: 'A',
                  dayOfWeek: weekday,
                  beginTime: '8:00',
                  endTime: '9:35',
                  place: '机房',
                  weeksAndTeachers: label,
                ),
              ),
          ],
        ),
      ],
    ),
  ).courses.single;
  test('非周一起始的教学周内匹配星期，单数字小时可解析', () {
    expect(laboratory(3).nextClass?.start, DateTime.utc(2026, 9, 2));
    expect(laboratory(3).nextClass?.end, DateTime.utc(2026, 9, 2, 1, 35));
    expect(laboratory(1).nextClass, isNull);
  });
  test('同地点节次保留不同周次与教师，首尾空白不产生重复', () {
    expect(
      laboratory(7).slots.map(
        (row) =>
            (row.presentation as ScheduleCoursePresentation).weeksAndTeachers,
      ),
      ['前半学期/甲', ' 后半学期/乙 '],
    );
  });
  test('取消关联可恢复，一对多不猜测', () {
    final course = build(overrides: {'first'}).courses.first;
    expect(
      course.judgeLinks
          .singleWhere((link) => link.judgeCourseId == 'first')
          .linked,
      false,
    );
    expect(course.assignments.length, 2);
    expect(build().courses.first.assignments.length, 3);
    expect(
      build(ambiguous: true).courses.expand((course) => course.judgeLinks),
      isEmpty,
    );
  });
  test('研究生、未导入和学期未知只列 SPOC 课程，保留全部作业', () {
    for (final hub in [
      build(graduate: true),
      build(imported: false),
      build(semester: null),
    ]) {
      expect(
        hub.courses.map((course) => course.key),
        unorderedEquals(['code:A', 'kcid:k3']),
      );
      expect(hub.courses.expand((course) => course.slots), isEmpty);
      expect(hub.courses.expand((course) => course.judgeLinks), isEmpty);
      expect(hub.allAssignments.length, 6);
    }
  });

  test('课程中心聚合关联课程的自建待办，忽略自建日程、未关联和已隐藏项并感知变更', () {
    AgendaEntry localEntry({
      required String id,
      required AgendaKind kind,
      required String title,
      String? courseKey,
      String? courseName,
      bool hidden = false,
      bool completed = false,
      String? due,
    }) {
      final dueTime = due == null
          ? null
          : AgendaTime(rfc3339: due, timezone: 'Asia/Shanghai');
      return AgendaEntry(
        local: AgendaOccurrence(
          itemId: id,
          recurrenceId: due ?? 'undated',
          content: AgendaContent(
            kind: kind,
            title: title,
            courseKey: courseKey,
            courseName: courseName,
            allDay: false,
            due: dueTime,
          ),
          completedAt: completed
              ? AgendaTime(
                  rfc3339: '2026-09-07T12:00:00+08:00',
                  timezone: 'Asia/Shanghai',
                )
              : null,
          overridden: false,
        ),
        timing: dueTime == null
            ? AgendaTiming(kind: AgendaTimingKind.undated)
            : AgendaTiming(kind: AgendaTimingKind.deadline, due: dueTime),
        sortTime: dueTime,
        soon: false,
        completed: completed,
        hidden: hidden,
      );
    }

    final taskA = localEntry(
      id: 't1',
      kind: AgendaKind.task,
      title: '完成实验报告',
      courseKey: 'code:A',
      courseName: name,
      due: '2026-09-10T23:59:00+08:00',
    );
    final taskOtherCourse = localEntry(
      id: 't2',
      kind: AgendaKind.task,
      title: '旧学期课程待办',
      courseKey: 'code:OLD',
      courseName: '旧课程',
    );
    final eventA = localEntry(
      id: 'e1',
      kind: AgendaKind.event,
      title: '课程复习日程',
      courseKey: 'code:A',
      courseName: name,
    );
    final unlinkedTask = localEntry(
      id: 't3',
      kind: AgendaKind.task,
      title: '未关联课程待办',
      courseKey: '  ',
    );
    final hiddenTask = localEntry(
      id: 't4',
      kind: AgendaKind.task,
      title: '已隐藏待办',
      courseKey: 'code:A',
      hidden: true,
    );

    final hub1 = buildCourseHub(
      termCode: term,
      graduate: true,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      data: CourseHubSourceData(
        spocCourses: catalog,
        localTodos: [taskA, taskOtherCourse, eventA, unlinkedTask, hiddenTask],
      ),
    );
    expect(hub1.allLocalTodos.map((e) => e.local!.itemId), ['t1', 't2']);
    final courseA = hub1.courses.singleWhere((c) => c.key == 'code:A');
    expect(courseA.localTodos.map((e) => e.local!.itemId), ['t1']);

    final taskAUpdated = localEntry(
      id: 't1',
      kind: AgendaKind.task,
      title: '完成实验报告',
      courseKey: 'code:A',
      courseName: name,
      due: '2026-09-10T23:59:00+08:00',
      completed: true,
    );
    final hub2 = buildCourseHub(
      termCode: term,
      graduate: true,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      data: CourseHubSourceData(
        spocCourses: catalog,
        localTodos: [taskAUpdated, taskOtherCourse],
      ),
    );
    expect(courseHubSameContent(hub1, hub1), isTrue);
    expect(courseHubSameContent(hub1, hub2), isFalse);
  });

  test('spocCourses 未就绪时 SPOC 作业按规范化课程名匹配唯一课程，就绪后恢复按 courseId 匹配', () {
    final pendingHub = buildCourseHub(
      termCode: term,
      graduate: false,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      schedule: CourseHubScheduleData(
        weeks: [
          CourseHubWeek(
            startDate: '2026-09-07',
            endDate: '2026-09-13',
            slots: [slot('A', 1)],
          ),
        ],
      ),
      data: CourseHubSourceData(
        spocCourses: const [],
        spocAssignments: [spoc('unmapped-id')],
        statuses: const {
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.loading,
          ),
        },
      ),
    );
    expect(
      pendingHub.courses
          .singleWhere((c) => c.key == 'code:A')
          .assignments
          .length,
      1,
    );

    final readyHub = buildCourseHub(
      termCode: term,
      graduate: false,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      schedule: CourseHubScheduleData(
        weeks: [
          CourseHubWeek(
            startDate: '2026-09-07',
            endDate: '2026-09-13',
            slots: [slot('A', 1)],
          ),
        ],
      ),
      data: CourseHubSourceData(
        spocCourses: catalog,
        spocAssignments: [spoc('missing')],
        statuses: const {
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
        },
      ),
    );
    expect(
      readyHub.courses.singleWhere((c) => c.key == 'code:A').assignments,
      isEmpty,
    );
  });

  test('assignmentCompletionOverrides 透传至 CourseHubAssignment 且参与内容变更比较', () {
    final spocKey = courseHubAssignmentAgendaKey(FeatureId.spoc, spoc('k1'))!;
    final judgeItem = judge('c1', '', '2026-09-20 23:59:59');
    final judgeKey = courseHubAssignmentAgendaKey(FeatureId.judge, judgeItem)!;
    final hubBase = buildCourseHub(
      termCode: term,
      graduate: false,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      data: CourseHubSourceData(
        spocCourses: catalog,
        spocAssignments: [spoc('k1')],
        judgeAssignments: [judgeItem],
      ),
    );
    final hubDone = buildCourseHub(
      termCode: term,
      graduate: false,
      now: DateTime.parse('2026-09-07T10:00:00+08:00'),
      data: CourseHubSourceData(
        spocCourses: catalog,
        spocAssignments: [spoc('k1')],
        judgeAssignments: [judgeItem],
        assignmentCompletionOverrides: {
          (spocKey.source, spocKey.upstreamId): true,
          (judgeKey.source, judgeKey.upstreamId): false,
        },
      ),
    );
    expect(hubDone.allAssignments[0].agendaCompleted, isTrue);
    expect(hubDone.allAssignments[1].agendaCompleted, isFalse);
    expect(courseHubSameContent(hubBase, hubDone), isFalse);
  });
}
