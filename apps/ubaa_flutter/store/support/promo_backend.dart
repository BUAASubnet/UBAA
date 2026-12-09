import 'dart:typed_data';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'promo_agenda.dart';
import 'promo_data.dart';
import 'promo_schoolwork.dart';

/// 日程需要已打开的本机账号；这里直接提供固定索引，不访问钥匙串或磁盘。
final class PromoAccountStore implements LocalAccountStore {
  const PromoAccountStore();

  @override
  Future<LocalAccountState> read() async => const LocalAccountState(
    account: LocalAccount(id: storeUsername, username: storeUsername),
    canRestore: true,
    generation: 1,
  );

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) => _readOnly();

  @override
  Future<Uint8List> cacheKey(LocalAccount account) => _readOnly();

  @override
  Future<void> signOut() => _readOnly();

  @override
  Future<void> resetAccountCacheKey(String accountId) async {}

  @override
  Future<void> removeAccount(String accountId) => _readOnly();

  Future<T> _readOnly<T>() async => throw UnsupportedError('示例账号仅供读取');
}

/// 宣传图从应用宿主进入正常页面，所有账号与查询均在内存中替换为示例数据。
final class PromoBackend implements BridgeAdapter {
  PromoBackend() {
    _client = _buildClient();
  }

  late final FakeBridgeSessionClient _client;

  FakeBridgeSessionClient _buildClient() {
    final client = FakeBridgeSessionClient(accountId: storeUsername);
    client.localCoreData[CoreSlotId.scheduleToday] = _scheduleDay(
      storeTerm,
      storeNow,
    );
    client.remoteCoreData[CoreSlotId.scheduleToday] =
        client.localCoreData[CoreSlotId.scheduleToday];
    client.localCoreData[CoreSlotId.scheduleWeeks] = _result(_weeks);
    client.remoteCoreData[CoreSlotId.scheduleWeeks] = _result(_weeks);
    client.localCoreData[CoreSlotId.scheduleTerms] = _result(_terms);
    client.remoteCoreData[CoreSlotId.scheduleTerms] = _result(_terms);
    client.localCoreData[CoreSlotId.spocAssignments] = _spoc(
      const FeatureQuery(),
    );
    client.remoteCoreData[CoreSlotId.spocAssignments] =
        client.localCoreData[CoreSlotId.spocAssignments];
    client.localCoreData[CoreSlotId.grades] = _grades(const FeatureQuery());
    client.remoteCoreData[CoreSlotId.grades] =
        client.localCoreData[CoreSlotId.grades];
    client.localCoreData[CoreSlotId.exams] = _exams(const FeatureQuery());
    client.remoteCoreData[CoreSlotId.exams] =
        client.localCoreData[CoreSlotId.exams];
    client.localCoreData[CoreSlotId.homeTodos] = _homeTodos();
    client.remoteCoreData[CoreSlotId.homeTodos] = _homeTodos();
    client.onFetchDynamicSlot = (key, forceRefresh, cancellation) async =>
        switch (key) {
          ScheduleWeekKey(:final term, :final week) => _schedule(
            FeatureQuery(
              view: FeatureQueryView.scheduleWeek,
              term: term,
              week: week,
            ),
          ),
          GradesTermKey(:final term) => _grades(FeatureQuery(term: term)),
          ExamArrangementKey(:final term) => _exams(FeatureQuery(term: term)),
          SpocDetailKey(:final assignmentId) => _spoc(
            FeatureQuery(
              view: FeatureQueryView.spocDetail,
              assignmentId: assignmentId,
            ),
          ),
          _ => _result([]),
        };
    return client;
  }

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    Object? appService,
  }) async => _client;

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    Object? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => (
    client: _client,
    snapshot: BootstrapData(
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
      campusProfile: PortalIdentity(
        identity: '本科生',
        department: '计算机学院',
        fetchedAt: storeNow,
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

FeatureResult _grades(FeatureQuery query) {
  if (query.view == FeatureQueryView.gradesTerms) {
    return _result(_terms);
  }
  final term = query.term ?? storeTerm;
  final grades = storeGrades(term);
  final overview = GradesTermOverview(
    requestTerm: term,
    termCode: term,
    grades: grades,
  );
  if (query.view == FeatureQueryView.gradesOverview) return _result([]);
  return _result([
    for (final grade in grades)
      if (switch (query.view) {
        FeatureQueryView.gradesScored => grade.score != null,
        FeatureQueryView.gradesMissing => grade.score == null,
        _ => true,
      })
        FeatureDetail(title: grade.courseName!, presentation: grade),
  ], overview: overview);
}

FeatureResult _exams(FeatureQuery query) {
  if (query.view == FeatureQueryView.examTerms) {
    return _result([_term(storeTerm, 1)]);
  }
  if (query.term != null && query.term != storeTerm) return _result([]);
  return _result([
    if (query.view != FeatureQueryView.examNotArranged)
      for (final exam in storeExams) exam.detail,
    if (query.view != FeatureQueryView.examArranged)
      for (final code in ['CS2105', 'EN2003'])
        FeatureDetail(
          title: storeCourse(code).name,
          presentation: ExamPresentation(
            arranged: false,
            requestTerm: storeTerm,
            courseNo: code,
          ),
        ),
  ]);
}

FeatureResult _spoc(FeatureQuery query) => _result([
  for (final assignment in storeAssignments)
    if (query.view != FeatureQueryView.spocDetail ||
        query.assignmentId == assignment.id)
      assignment.detail(expanded: query.view == FeatureQueryView.spocDetail),
], overview: const SpocTermOverview(termCode: storeTerm, termName: '秋季学期'));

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
