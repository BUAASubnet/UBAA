import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'promo_agenda.dart';
import 'promo_data.dart';
import 'promo_schoolwork.dart';

FakeBridgeAdapter createPromoAdapter() {
  FakeBridgeSessionClient buildClient() {
    final client = FakeBridgeSessionClient(accountId: storeUsername);
    client.localCoreData.addAll({
      CoreSlotId.scheduleToday: _scheduleDay(storeTerm, storeNow),
      CoreSlotId.scheduleWeek: _scheduleWeek(storeTerm, storeWeek),
      CoreSlotId.scheduleWeeks: _weeksResult(storeTerm),
      CoreSlotId.scheduleTerms: _termsResult(),
      CoreSlotId.spocAssignments: _spocAssignments(),
      CoreSlotId.grades: _grades(storeTerm),
      CoreSlotId.exams: _exams(storeTerm),
      CoreSlotId.examTerms: _examTerms(),
      CoreSlotId.homeTodos: _homeTodos(),
    });
    client.remoteCoreData.addAll(client.localCoreData);
    client.onFetchDynamicSlot = (key, forceRefresh, cancellation) async =>
        switch (key) {
          ScheduleWeeksKey(:final term) => _weeksResult(term),
          ScheduleWeekKey(:final term, :final week) => _scheduleWeek(
            term,
            week,
          ),
          GradesTermKey(:final term) => _grades(term),
          ExamArrangementKey(:final term) => _exams(term),
          SpocDetailKey(:final assignmentId) => _spocDetail(assignmentId),
          _ => client.defaultDynamicValue(key),
        };
    return client;
  }

  return FakeBridgeAdapter(
    openClientFactory: buildClient,
    accountClientFactory: (_, _) => buildClient(),
    bootstrapFactory: (_, _) => BootstrapData(
      todaySchedule: _scheduleDay(storeTerm, storeNow),
      weekSchedule: _scheduleWeek(storeTerm, storeWeek),
      homeTodos: _homeTodos(),
      maskedProfile: const UserSummary(
        username: storeUsername,
        displayName: storeDisplayName,
        department: '计算机学院',
      ),
      displayProfile: const UserSummary(
        username: storeUsername,
        displayName: storeDisplayName,
        department: '计算机学院',
      ),
      campusProfile: PortalProfile(
        identity: '本科生',
        department: '计算机学院',
        fetchedAt: storeNow.millisecondsSinceEpoch ~/ 1000,
      ),
      mutationSeq: 1,
      accountEpoch: 1,
      fetchedAt: storeNow,
    ),
  );
}

List<HomeTodo> _homeTodos() {
  final todos = <HomeTodo>[
    for (final assignment in storeAssignments)
      if (!assignment.submitted)
        formatHomeTodo(
          storeAssignmentAgenda(assignment),
          now: homeCampusTime(storeNow),
          navigation: assignment.navigation,
        ),
  ];
  todos.sort((a, b) => a.sortTime.compareTo(b.sortTime));
  return todos;
}

ReadResult<T> _online<T>(T data, {String? scopeDate, String? scopeTerm}) =>
    ReadResult<T>(
      data: data,
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: storeUsername,
        origin: DataOrigin.online,
        fetchedAt: storeNow,
        complete: true,
        savedForOffline: false,
        scopeDate: scopeDate,
        scopeTerm: scopeTerm,
      ),
    );

ReadResult<WeeklySchedule> _scheduleWeek(String term, int week) => _online(
  WeeklySchedule(
    code: term,
    name: '',
    sectionTimes: storeSections,
    arrangedList: <CourseClass>[
      if (term == storeTerm)
        for (final course in storeCourses)
          if (course.occursIn(week))
            CourseClass(
              courseCode: course.code,
              courseName: course.name,
              credit: course.credit,
              dayOfWeek: course.day,
              beginSection: course.begin,
              endSection: course.end,
              beginTime: course.beginTime,
              endTime: course.endTime,
              placeName: course.place,
              weeksAndTeachers: course.weeksAndTeachers,
              color: course.color,
            ),
    ],
  ),
);

ReadResult<BridgeTodaySchedule> _scheduleDay(String term, DateTime instant) {
  final day = homeCampusTime(instant);
  final week = homeWeekOn(_weeks, day, term: term);
  final dateKey = storeDateKey(day);
  return _online(
    BridgeTodaySchedule(
      date: dateKey,
      classes: <TodayClass>[
        if (week != null)
          for (final course in storeCourses)
            if (course.day == day.weekday && course.occursIn(week.serialNumber))
              TodayClass(
                bizName: course.name,
                time: course.time,
                place: course.place,
              ),
      ],
    ),
    scopeDate: dateKey,
  );
}

final _weeks = <Week>[
  for (var week = 1; week <= storeWeekCount; week++)
    Week(
      term: storeTerm,
      serialNumber: week,
      curWeek: week == storeWeek,
      name: '第 $week 周',
      startDate: storeDateKey(storeDate(week, 1)),
      endDate: storeDateKey(storeDate(week, 7)),
    ),
];

ReadResult<List<Week>> _weeksResult(String term) =>
    _online(term == storeTerm ? _weeks : const <Week>[]);

final _terms = <Term>[
  _term(storeTerm, 1),
  _term(storePreviousTerm, 2),
  _term(storeEarlierTerm, 3),
];

ReadResult<List<Term>> _termsResult() => _online(_terms);

Term _term(String code, int index) {
  final [first, second, part] = code.split('-');
  return Term(
    itemCode: code,
    itemName: '$first–$second 学年${part == '1' ? '秋季' : '春季'}学期',
    selected: index == 1,
    itemIndex: index,
  );
}

ReadResult<GradeData> _grades(String term) =>
    _online(GradeData(termCode: term, grades: storeGrades(term)));

ReadResult<List<Term>> _examTerms() => _online(<Term>[_term(storeTerm, 1)]);

ReadResult<ExamArrangement> _exams(String term) => _online(
  term != storeTerm
      ? const ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[])
      : ExamArrangement(
          arranged: [for (final exam in storeExams) exam.exam],
          notArranged: [
            for (final code in const ['CS2105', 'EN2003'])
              Exam(courseName: storeCourse(code).name, courseNo: code),
          ],
        ),
  scopeTerm: term,
);

ReadResult<SpocAssignments> _spocAssignments() => _online(
  SpocAssignments(
    termCode: storeTerm,
    termName: '秋季学期',
    assignments: [
      for (final assignment in storeAssignments) assignment.summary,
    ],
  ),
);

ReadResult<SpocAssignmentDetail> _spocDetail(String assignmentId) {
  final assignment = storeAssignments.firstWhere(
    (item) => item.id == assignmentId,
    orElse: () => storeAssignments.first,
  );
  return _online(assignment.detail);
}
