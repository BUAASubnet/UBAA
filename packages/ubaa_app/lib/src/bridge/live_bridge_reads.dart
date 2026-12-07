import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../presentation/grades.dart';
import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'bridge_adapter.dart';
import 'features/academic/projection.dart';
import 'features/bykc/projection.dart';
import 'features/cgyy/projection.dart';
import 'features/evaluation/projection.dart';
import 'features/schedule/projection.dart';
import 'features/signin/projection.dart';
import 'features/spoc/projection.dart';
import 'features/ygdk/projection.dart';
import 'home/agenda_projection.dart';
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalCoreSlot(
  BridgeClient client,
  CoreSlotId id, {
  String? activeTerm,
  String accountId = '',
  BridgeAgendaStore? agendaStore,
}) {
  switch (id) {
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
      return _readLocalAcademicSlot(
        client,
        id,
        activeTerm: activeTerm,
        accountId: accountId,
      );
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
      return _readLocalServiceSlot(client, id);
    case CoreSlotId.homeTodos:
      return _readLocalHomeTodos(
        client,
        accountId: accountId,
        agendaStore: agendaStore,
      );
    case CoreSlotId.courseHub:
      return Future<Object?>.value();
  }
}

Future<Object?> _readLocalAcademicSlot(
  BridgeClient client,
  CoreSlotId id, {
  String? activeTerm,
  String accountId = '',
}) async {
  switch (id) {
    case CoreSlotId.scheduleToday:
      final r = await client.readTodayCached();
      if (r == null) return null;
      return _todayResult(
        r.data,
        bridgeCacheTime(r.fetchedAt.toInt()),
        r.complete,
        true,
        route: bridgeToConnectionMode(r.sourceRoute),
        accountId: accountId,
      );
    case CoreSlotId.scheduleTerms:
      final r = await client.readAcademicTermsCached();
      return r == null
          ? null
          : _termsResult(r.data, route: bridgeToConnectionMode(r.sourceRoute));
    case CoreSlotId.scheduleWeeks:
      final term = activeTerm ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final r = await client.readAcademicWeeksCached(term: term);
      return r == null
          ? null
          : bridgeWeeksResult(
              r.data,
              route: bridgeToConnectionMode(r.sourceRoute),
            );
    case CoreSlotId.scheduleWeek:
      final term = activeTerm ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final weeks = await client.readAcademicWeeksCached(term: term);
      final weekNum = weeks?.data
          .where((w) => w.curWeek)
          .firstOrNull
          ?.serialNumber;
      if (weekNum == null) return null;
      final r = await client.readAcademicWeekCached(term: term, week: weekNum);
      if (r == null) return null;
      return bridgeWeekResult(
        r.data,
        bridgeCacheTime(r.fetchedAt.toInt()),
        r.complete,
        true,
        route: bridgeToConnectionMode(r.sourceRoute),
        accountId: accountId,
      );
    case CoreSlotId.exams:
      final terms = await client.readExamTermsCached();
      final term = terms?.data.where((t) => t.selected).firstOrNull?.itemCode;
      if (term == null) return null;
      final r = await client.readAcademicExamsCached(term: term);
      return r == null
          ? null
          : bridgeExamsResult(
              r.data,
              term,
              bridgeToConnectionMode(r.sourceRoute),
            );
    case CoreSlotId.grades:
      final term = activeTerm ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final r = await client.readAcademicGradesCached(term: term);
      return r == null
          ? null
          : bridgeGradesResult(
              r.data,
              term,
              bridgeToConnectionMode(r.sourceRoute),
            );
    case CoreSlotId.importedSchedule:
      final term = activeTerm ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final weeks = await client.readCourseHubScheduleCached(term: term);
      return _mapCourseHubWeeks(weeks);
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<Object?> _readLocalServiceSlot(
  BridgeClient client,
  CoreSlotId id,
) async {
  switch (id) {
    case CoreSlotId.spocAssignments:
      final r = await client.readHomeSpocCached();
      return r == null
          ? null
          : bridgeMapSpocHome(r.data, bridgeToConnectionMode(r.sourceRoute));
    case CoreSlotId.judgeSummaries:
      final r = await client.readJudgeCached(includeExpired: false);
      if (r == null) return null;
      final details = bridgeJudgeSummaryDetails(r.data, includeExpired: false);
      return bridgeCountResult(
        details.length,
        '项希冀作业',
        details: details,
        resolvedRoute: bridgeToConnectionMode(r.sourceRoute),
      );
    case CoreSlotId.evaluation:
      return _readLocalEvaluation(client);
    case CoreSlotId.ygdk:
      return _readLocalYgdk(client);
    case CoreSlotId.bykcChosen:
      final r = await client.readBykcChosenCached();
      if (r == null) return null;
      return bridgeProjectBykcChosen(
        r.data.courses.map(bridgeCachedBykcChosen).toList(growable: false),
        bridgeToConnectionMode(r.sourceRoute),
        persisted: true,
      );
    case CoreSlotId.cgyyOrders:
      final r = await client.readCgyyOrdersCached(page: 0, size: 20);
      if (r == null) return null;
      return bridgeMapCgyyOrdersResult(
        bridgeCachedCgyyOrdersPage(r.data),
        bridgeToConnectionMode(r.sourceRoute),
      );
    case CoreSlotId.signinToday:
      return _readLocalSignin(client);
    case CoreSlotId.campusProfile:
      final r = await client.readProfileCached();
      return r == null
          ? null
          : bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
    case CoreSlotId.campusMetrics:
      final r = await client.readCampusCached(
        query: BridgeCampusCacheQuery.metrics,
      );
      final metrics = r?.data.metrics;
      return metrics == null ? null : mapBridgeCampusMetrics(metrics);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<List<HomeTodo>> _readLocalHomeTodos(
  BridgeClient client, {
  String accountId = '',
  BridgeAgendaStore? agendaStore,
}) async {
  final snapshots = <FeatureId, FeatureSnapshot>{};
  void addSnap(FeatureId f, Object? res) {
    if (res is FeatureResult) {
      snapshots[f] = FeatureSnapshot(
        feature: f,
        status: res.isEmpty
            ? FeatureLoadStatus.empty
            : FeatureLoadStatus.success,
        summary: res.summary,
        overview: res.overview,
        details: res.details,
        resolvedRoute: res.resolvedRoute,
        evidence: res.evidence,
        readContext: FeatureReadContext(requestRevision: 0),
      );
    }
  }

  addSnap(
    FeatureId.spoc,
    await _readLocalServiceSlot(client, CoreSlotId.spocAssignments),
  );
  addSnap(
    FeatureId.judge,
    await _readLocalServiceSlot(client, CoreSlotId.judgeSummaries),
  );
  addSnap(FeatureId.ygdk, await _readLocalServiceSlot(client, CoreSlotId.ygdk));
  addSnap(
    FeatureId.signin,
    await _readLocalServiceSlot(client, CoreSlotId.signinToday),
  );
  addSnap(
    FeatureId.bykc,
    await _readLocalServiceSlot(client, CoreSlotId.bykcChosen),
  );
  addSnap(
    FeatureId.cgyy,
    await _readLocalServiceSlot(client, CoreSlotId.cgyyOrders),
  );
  addSnap(
    FeatureId.exam,
    await _readLocalAcademicSlot(
      client,
      CoreSlotId.exams,
      accountId: accountId,
    ),
  );

  WeekPresentation? currentWeek;
  ConnectionMode? weekRoute;
  final weeksRes = await _readLocalAcademicSlot(
    client,
    CoreSlotId.scheduleWeeks,
    accountId: accountId,
  );
  if (weeksRes is FeatureResult) {
    weekRoute = weeksRes.resolvedRoute;
    for (final d in weeksRes.details) {
      final p = d.presentation;
      if (p is WeekPresentation && p.current) {
        currentWeek = p;
        break;
      }
    }
  }

  final projection = await projectLiveHomeTodos(
    HomeTodoRequest(
      snapshots: snapshots,
      now: DateTime.now(),
      accountId: accountId.isEmpty ? null : accountId,
      currentWeek: currentWeek,
      currentWeekRoute: weekRoute,
    ),
    agendaStore: agendaStore,
  );
  return projection.todos;
}

Future<Object?> _readLocalEvaluation(BridgeClient client) async {
  final r = await client.readEvaluationCached();
  if (r == null) return null;
  final res = BridgeEvaluationCoursesResponse(
    progress: r.data.progress,
    courses: [
      for (final c in r.data.courses)
        BridgeEvaluationCourse(
          id: c.id,
          kcmc: c.kcmc,
          bpmc: c.bpmc,
          isEvaluated: c.isEvaluated,
          submitEligibility: BridgeActionEligibility.unknown,
        ),
    ],
  );
  return bridgeMapEvaluationResult(res, bridgeToConnectionMode(r.sourceRoute));
}

Future<Object?> _readLocalYgdk(BridgeClient client) async {
  final r = await client.readHomeYgdkCached();
  if (r == null) return null;
  final overview = BridgeYgdkOverview(
    summary: r.data.summary,
    classifyId: r.data.classifyId,
    classifyName: r.data.classifyName,
    defaultItemId: r.data.defaultItemId,
    defaultItemName: r.data.defaultItemName,
    items: [
      for (final item in r.data.items)
        BridgeYgdkItem(
          itemId: item.itemId,
          name: item.name,
          kind: item.kind,
          sort: item.sort,
          submitEligibility: BridgeActionEligibility.unknown,
        ),
    ],
  );
  return bridgeMapYgdkOverviewResult(
    overview,
    bridgeToConnectionMode(r.sourceRoute),
  );
}

Future<Object?> _readLocalSignin(BridgeClient client) async {
  final r = await client.readHomeSigninCached();
  if (r == null) return null;
  final classes = [
    for (final item in r.data)
      BridgeSigninClass(
        courseId: item.courseId,
        courseName: item.courseName,
        classBeginTime: item.classBeginTime,
        classEndTime: item.classEndTime,
        signStatus: item.signStatus,
        signinEligibility: BridgeActionEligibility.unknown,
      ),
  ];
  return bridgeMapSigninHome(
    classes,
    const FeatureQuery(),
    bridgeToConnectionMode(r.sourceRoute),
    persisted: true,
  );
}

Future<Object?> fetchLiveCoreSlot(
  BridgeClient client,
  CoreSlotId id, {
  bool forceRefresh = false,
  RequestCancellation? cancellation,
  String accountId = '',
  BridgeAgendaStore? agendaStore,
}) {
  switch (id) {
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleSlot(client, id, accountId: accountId);
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
      return _fetchCoreAcademicSlot(client, id);
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
      return _fetchCoreServiceSlot(client, id, forceRefresh: forceRefresh);
    case CoreSlotId.homeTodos:
      return _readLocalHomeTodos(
        client,
        accountId: accountId,
        agendaStore: agendaStore,
      );
    case CoreSlotId.courseHub:
      return Future<Object?>.value();
  }
}

Future<Object?> _fetchCoreScheduleSlot(
  BridgeClient client,
  CoreSlotId id, {
  String accountId = '',
}) async {
  switch (id) {
    case CoreSlotId.scheduleToday:
      final r = await client.scheduleToday();
      return _todayResult(
        r.data,
        DateTime.now(),
        true,
        true,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
        accountId: accountId,
      );
    case CoreSlotId.scheduleTerms:
      final r = await client.scheduleTerms();
      return _termsResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _resolveCurrentTerm(client);
      if (term == null) return const FeatureResult.empty();
      final r = await client.scheduleWeeks(term: term);
      return bridgeWeeksResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleWeek(client, accountId: accountId);
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<Object?> _fetchCoreServiceSlot(
  BridgeClient client,
  CoreSlotId id, {
  required bool forceRefresh,
}) async {
  switch (id) {
    case CoreSlotId.spocAssignments:
      final r = await client.scanSpoc();
      return bridgeMapSpocHome(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.judgeSummaries:
      final r = await client.scanJudge(
        includeExpired: false,
        forceRefresh: forceRefresh,
      );
      final details = bridgeJudgeSummaryDetails(r.data, includeExpired: false);
      return bridgeCountResult(
        details.length,
        '项希冀作业',
        details: details,
        resolvedRoute: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.evaluation:
      final r = await client.scanEvaluation();
      return bridgeMapEvaluationResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.ygdk:
      final r = await client.ygdkOverview();
      return bridgeMapYgdkOverviewResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.bykcChosen:
      final r = await client.bykcChosenCourses();
      return bridgeProjectBykcChosen(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.cgyyOrders:
      final r = await client.cgyyOrders(page: 0, size: 20);
      return bridgeMapCgyyOrdersResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.signinToday:
      final r = await client.signinToday();
      return bridgeMapSigninHome(
        r.data,
        const FeatureQuery(),
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.campusProfile:
      final r = await client.userInfo();
      return bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
    case CoreSlotId.campusMetrics:
      final r = await client.campusMetrics();
      return mapBridgeCampusMetrics(r.data);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<Object?> _fetchCoreScheduleWeek(
  BridgeClient client, {
  String accountId = '',
}) async {
  final term = await _resolveCurrentTerm(client);
  if (term == null) return const FeatureResult.empty();
  final weeksRes = await client.scheduleWeeks(term: term);
  final weekNum =
      weeksRes.data.where((w) => w.curWeek).firstOrNull?.serialNumber ?? 1;
  final r = await client.scheduleWeek(term: term, week: weekNum);
  return bridgeWeekResult(
    r.data,
    DateTime.now(),
    true,
    true,
    route: bridgeToConnectionMode(r.route.resolvedRoute),
    accountId: accountId,
  );
}

Future<Object?> _fetchCoreAcademicSlot(
  BridgeClient client,
  CoreSlotId id,
) async {
  switch (id) {
    case CoreSlotId.exams:
      final terms = (await client.examTerms()).data;
      final term =
          terms.where((t) => t.selected).firstOrNull?.itemCode ??
          terms.firstOrNull?.itemCode;
      if (term == null) return const FeatureResult.empty();
      final r = await client.examArrangement(term: term);
      return bridgeExamsResult(
        r.data,
        term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.grades:
      final term = await _resolveCurrentTerm(client);
      if (term == null) return const FeatureResult.empty();
      final r = await client.grades(term: term);
      return bridgeGradesResult(
        r.data,
        term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.importedSchedule:
      final term = await _resolveCurrentTerm(client);
      if (term == null) return const <CourseHubWeek>[];
      final res = await client.scanScheduleImport(term: term);
      return _mapCourseHubWeeks(res.weeks);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

List<CourseHubWeek> _mapCourseHubWeeks(List<BridgeCourseHubWeek> weeks) => [
  for (final w in weeks)
    CourseHubWeek(
      startDate: w.week.startDate,
      endDate: w.week.endDate,
      slots: [
        for (final s in w.schedule.arrangedList)
          bridgeMapScheduleCourseDetail(s),
      ],
    ),
];

Future<String?> _currentCachedTermCode(BridgeClient client) async {
  final terms = await client.readAcademicTermsCached();
  return terms?.data.where((t) => t.selected).firstOrNull?.itemCode ??
      terms?.data.firstOrNull?.itemCode;
}

Future<String?> _resolveCurrentTerm(BridgeClient client) async {
  final cached = await _currentCachedTermCode(client);
  if (cached != null) return cached;
  final terms = (await client.scheduleTerms()).data;
  return terms.where((t) => t.selected).firstOrNull?.itemCode ??
      terms.firstOrNull?.itemCode;
}

FeatureResult _todayResult(
  List<BridgeTodayClass> items,
  DateTime fetchedAt,
  bool complete,
  bool saved, {
  ConnectionMode? route,
  String accountId = '',
}) {
  final details = [for (final item in items) bridgeTodayDetail(item)];
  final evidence = DataEvidence(
    origin: saved ? DataOrigin.persisted : DataOrigin.online,
    fetchedAt: fetchedAt,
    complete: complete,
    savedForOffline: saved,
    accountId: accountId,
  );
  return details.isEmpty
      ? FeatureResult.empty(evidence: evidence, resolvedRoute: route)
      : FeatureResult.success(
          summary: '${details.length}门今日课程',
          details: details,
          evidence: evidence,
          resolvedRoute: route,
        );
}

FeatureResult _termsResult(List<BridgeTerm> items, {ConnectionMode? route}) {
  final details = [
    for (final item in items)
      FeatureDetail(
        title: item.itemName,
        presentation: TermPresentation(
          code: item.itemCode,
          selected: item.selected,
          index: item.itemIndex,
        ),
      ),
  ];
  return bridgeCountResult(
    details.length,
    '个学期',
    details: details,
    resolvedRoute: route,
  );
}

FeatureResult bridgeWeeksResult(
  List<BridgeWeek> items, {
  ConnectionMode? route,
}) {
  final details = [
    for (final w in items)
      FeatureDetail(
        title: w.name,
        presentation: WeekPresentation(
          requestTerm: w.term,
          responseTerm: w.term,
          number: w.serialNumber,
          current: w.curWeek,
          startDate: w.startDate,
          endDate: w.endDate,
        ),
      ),
  ];
  return bridgeCountResult(
    details.length,
    '个教学周',
    details: details,
    resolvedRoute: route,
  );
}

FeatureResult bridgeWeekResult(
  BridgeWeeklySchedule week,
  DateTime fetchedAt,
  bool complete,
  bool saved, {
  ConnectionMode? route,
  String accountId = '',
}) {
  final details = [
    for (final c in week.arrangedList) bridgeMapScheduleCourseDetail(c),
  ];
  final overview = bridgeScheduleOverview(week, details);
  final evidence = DataEvidence(
    origin: saved ? DataOrigin.persisted : DataOrigin.online,
    fetchedAt: fetchedAt,
    complete: complete,
    savedForOffline: saved,
    accountId: accountId,
  );
  return details.isEmpty
      ? FeatureResult.empty(
          overview: overview,
          evidence: evidence,
          resolvedRoute: route,
        )
      : FeatureResult.success(
          summary: '${details.length}门课程',
          overview: overview,
          details: details,
          evidence: evidence,
          resolvedRoute: route,
        );
}

FeatureResult bridgeExamsResult(
  BridgeExamArrangement data,
  String term,
  ConnectionMode route,
) {
  final details = [
    for (final e in data.arranged)
      bridgeMapExamDetail(e, arranged: true, requestTerm: term),
    for (final e in data.notArranged)
      bridgeMapExamDetail(e, arranged: false, requestTerm: term),
  ];
  return bridgeCountResult(
    details.length,
    '场考试',
    details: details,
    resolvedRoute: route,
  );
}

FeatureResult bridgeGradesResult(
  BridgeGradeData data,
  String term,
  ConnectionMode route,
) {
  final grades = [for (final g in data.grades) bridgeMapGradePresentation(g)];
  final overview = GradesTermOverview(
    requestTerm: term,
    termCode: term,
    grades: grades,
  );
  return projectGrades(overview, FeatureQueryView.summary, route);
}
