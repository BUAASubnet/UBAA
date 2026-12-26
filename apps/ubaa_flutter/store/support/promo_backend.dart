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
      CoreSlotId.scheduleWeeks: _result(_weeks),
      CoreSlotId.scheduleTerms: _result(_terms),
      CoreSlotId.spocAssignments: _spocAssignments(),
      CoreSlotId.grades: _grades(storeTerm),
      CoreSlotId.exams: _exams(storeTerm),
      CoreSlotId.examTerms: _examTerms(),
      CoreSlotId.homeTodos: _homeTodos(),
    });
    client.remoteCoreData.addAll(client.localCoreData);
    client.onFetchDynamicSlot = (key, forceRefresh, cancellation) async =>
        switch (key) {
          ScheduleWeekKey(:final term, :final week) => _schedule(
            FeatureQuery(
              view: FeatureQueryView.scheduleWeek,
              term: term,
              week: week,
            ),
          ),
          GradesTermKey(:final term) => _grades(term),
          ExamArrangementKey(:final term) => _exams(term),
          SpocDetailKey(:final assignmentId) => _spocDetail(assignmentId),
          _ => _result([]),
        };
    return client;
  }

  return FakeBridgeAdapter(
    openClientFactory: buildClient,
    accountClientFactory: (_, _) => buildClient(),
    bootstrapFactory: (_, _) => BootstrapData(
      todaySchedule: _scheduleDay(storeTerm, storeNow),
      weekSchedule: _result(_weeks),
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

FeatureResult _schedule(FeatureQuery query) {
  final term = query.term ?? storeTerm;
  final week = query.week ?? storeWeek;
  return switch (query.view) {
    FeatureQueryView.scheduleTerms => _result(_terms),
    FeatureQueryView.scheduleWeeks => _result(term == storeTerm ? _weeks : []),
    FeatureQueryView.scheduleWeek => _result([
      if (term == storeTerm)
        for (final course in storeCourses)
          if (course.occursIn(week))
            FeatureDetail(
              title: course.name,
              presentation: ScheduleCoursePresentation(
                courseCode: course.code,
                credit: course.credit,
                dayOfWeek: course.day,
                beginSection: course.begin,
                endSection: course.end,
                beginTime: course.beginTime,
                endTime: course.endTime,
                place: course.place,
                weeksAndTeachers: course.weeksAndTeachers,
                color: course.color,
              ),
            ),
    ], overview: ScheduleWeekOverview(code: term, sectionTimes: storeSections)),
    FeatureQueryView.summary || FeatureQueryView.scheduleToday => _scheduleDay(
      term,
      query.date ?? storeNow,
    ),
    _ => _result([]),
  };
}

FeatureResult _scheduleDay(String term, DateTime instant) {
  final day = homeCampusTime(instant);
  final week = homeWeekOn(
    _weeks.map((d) => d.presentation).whereType<WeekPresentation>(),
    day,
    term: term,
  );
  return _result([
    if (week != null)
      for (final course in storeCourses)
        if (course.day == day.weekday && course.occursIn(week.number))
          FeatureDetail(
            title: course.name,
            presentation: TodayCoursePresentation(
              time: course.time,
              place: course.place,
            ),
          ),
  ], scopeDate: storeDateKey(day));
}

final _weeks = <FeatureDetail>[
  for (var week = 1; week <= storeWeekCount; week++)
    FeatureDetail(
      title: '第 $week 周',
      presentation: WeekPresentation(
        requestTerm: storeTerm,
        responseTerm: storeTerm,
        number: week,
        current: week == storeWeek,
        startDate: storeDateKey(storeDate(week, 1)),
        endDate: storeDateKey(storeDate(week, 7)),
      ),
    ),
];

final _terms = [
  _term(storeTerm, 1),
  _term(storePreviousTerm, 2),
  _term(storeEarlierTerm, 3),
];

FeatureDetail _term(String code, int index) {
  final [first, second, part] = code.split('-');
  return FeatureDetail(
    title: '$first–$second 学年${part == '1' ? '秋季' : '春季'}学期',
    presentation: TermPresentation(
      code: code,
      selected: index == 1,
      index: index,
    ),
  );
}

ReadResult<GradeData> _grades(String term) => ReadResult<GradeData>(
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: storeUsername,
    origin: DataOrigin.online,
    fetchedAt: storeNow,
    complete: true,
    savedForOffline: false,
  ),
  data: GradeData(termCode: term, grades: storeGrades(term)),
);

ReadResult<List<Term>> _examTerms() {
  final [first, second, part] = storeTerm.split('-');
  return ReadResult<List<Term>>(
    resolvedRoute: ConnectionMode.direct,
    evidence: DataEvidence(
      accountId: storeUsername,
      origin: DataOrigin.online,
      fetchedAt: storeNow,
      complete: true,
      savedForOffline: false,
    ),
    data: <Term>[
      Term(
        itemCode: storeTerm,
        itemName: '$first–$second 学年${part == '1' ? '秋季' : '春季'}学期',
        selected: true,
        itemIndex: 1,
      ),
    ],
  );
}

ReadResult<ExamArrangement> _exams(String term) => ReadResult<ExamArrangement>(
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: storeUsername,
    origin: DataOrigin.online,
    fetchedAt: storeNow,
    complete: true,
    savedForOffline: false,
    scopeTerm: term,
  ),
  data: term != storeTerm
      ? const ExamArrangement(arranged: <Exam>[], notArranged: <Exam>[])
      : ExamArrangement(
          arranged: [for (final exam in storeExams) exam.exam],
          notArranged: [
            for (final code in const ['CS2105', 'EN2003'])
              Exam(courseName: storeCourse(code).name, courseNo: code),
          ],
        ),
);

ReadResult<SpocAssignments> _spocAssignments() => ReadResult<SpocAssignments>(
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: storeUsername,
    origin: DataOrigin.online,
    fetchedAt: storeNow,
    complete: true,
    savedForOffline: false,
  ),
  data: SpocAssignments(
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
  return ReadResult<SpocAssignmentDetail>(
    resolvedRoute: ConnectionMode.direct,
    evidence: DataEvidence(
      accountId: storeUsername,
      origin: DataOrigin.online,
      fetchedAt: storeNow,
      complete: true,
      savedForOffline: false,
    ),
    data: assignment.detail,
  );
}

FeatureResult _result(
  List<FeatureDetail> details, {
  FeatureOverview? overview,
  String? scopeDate,
}) {
  final evidence = DataEvidence(
    accountId: storeUsername,
    origin: DataOrigin.online,
    fetchedAt: storeNow,
    complete: true,
    savedForOffline: false,
    scopeDate: scopeDate,
  );
  return details.isEmpty
      ? FeatureResult.empty(
          overview: overview,
          evidence: evidence,
          resolvedRoute: ConnectionMode.direct,
        )
      : FeatureResult.success(
          details: details,
          overview: overview,
          evidence: evidence,
          resolvedRoute: ConnectionMode.direct,
        );
}
