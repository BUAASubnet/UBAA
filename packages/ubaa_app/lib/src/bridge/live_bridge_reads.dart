import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../presentation/grades.dart';
import '../store/resource_keys.dart';
import 'bridge_adapter.dart';
import 'features/academic/graduate_projection.dart';
import 'features/academic/projection.dart';
import 'features/bykc/projection.dart';
import 'features/campus_ihome_finance.dart';
import 'features/cgyy/projection.dart';
import 'features/evaluation/projection.dart';
import 'features/schedule/projection.dart';
import 'features/schedule/today_result.dart';
import 'features/signin/projection.dart';
import 'features/spoc/files.dart';
import 'features/spoc/judge_scan_projection.dart';
import 'features/spoc/projection.dart';
import 'features/spoc/home_read.dart';
import 'features/ygdk/projection.dart';
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalCoreSlot(
  BridgeClient client,
  CoreSlotId id, {
  String? scopeKey,
  String accountId = '',
}) {
  switch (id) {
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
      return _readLocalAcademicSlot(
        client,
        id,
        scopeKey: scopeKey,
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
    case CoreSlotId.portalIdentity:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.networkUsage:
      return _readLocalServiceSlot(client, id, accountId: accountId);
    case CoreSlotId.spocCourses:
    case CoreSlotId.courseHub:
      return Future<Object?>.value();
    case CoreSlotId.homeTodos:
      return Future<Object?>.value();
  }
}

Future<Object?> _readLocalAcademicSlot(
  BridgeClient client,
  CoreSlotId id, {
  String? scopeKey,
  String accountId = '',
}) async {
  switch (id) {
    case CoreSlotId.scheduleToday:
      final r = await client.readTodayCached();
      if (r == null) return null;
      return bridgeTodayResult(
        r.data,
        evidence: DataEvidence(
          origin: DataOrigin.persisted,
          fetchedAt: bridgeCacheTime(r.fetchedAt.toInt()),
          complete: r.complete,
          savedForOffline: true,
          accountId: accountId,
          scopeDate: r.date,
        ),
        route: bridgeToConnectionMode(r.sourceRoute),
      );
    case CoreSlotId.scheduleTerms:
      final r = await client.readAcademicTermsCached();
      if (r == null) return null;
      return _withEvidence(
        _termsResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.examTerms:
      final r = await client.readExamTermsCached();
      if (r == null) return null;
      return _withEvidence(
        _termsResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _currentCachedTermCode(client);
      if (term == null) return null;
      final r = await client.readAcademicWeeksCached(term: term);
      if (r == null) return null;
      return _withEvidence(
        bridgeWeeksResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.scheduleWeek:
      return _readLocalScheduleWeek(client, accountId: accountId);
    case CoreSlotId.exams:
      return _readLocalExams(client, accountId: accountId);
    case CoreSlotId.grades:
      final term = await _currentCachedTermCode(client);
      if (term == null) return null;
      final r = await client.readAcademicGradesCached(term: term);
      if (r == null) return null;
      return _withEvidence(
        bridgeGradesResult(r.data, term, bridgeToConnectionMode(r.sourceRoute)),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.importedSchedule:
      final term = scopeKey ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final weeks = await client.readCourseHubScheduleCached(term: term);
      if (weeks.isEmpty) return null;
      return _mapCourseHubWeeks(weeks);
    case CoreSlotId.spocAssignments:
    case CoreSlotId.spocCourses:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.portalIdentity:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.networkUsage:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<Object?> _readLocalServiceSlot(
  BridgeClient client,
  CoreSlotId id, {
  String accountId = '',
}) async {
  switch (id) {
    case CoreSlotId.spocAssignments:
      final r = await client.readHomeSpocCached();
      if (r == null) return null;
      return _withEvidence(
        bridgeMapSpocHome(r.data, bridgeToConnectionMode(r.sourceRoute)),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.judgeSummaries:
      final r = await client.readJudgeCached(includeExpired: false);
      if (r == null) return null;
      return projectCachedJudge(r, accountId: accountId);
    case CoreSlotId.evaluation:
      return _readLocalEvaluation(client, accountId: accountId);
    case CoreSlotId.ygdk:
      return _readLocalYgdk(client, accountId: accountId);
    case CoreSlotId.bykcChosen:
      final r = await client.readBykcChosenCached();
      if (r == null) return null;
      return _withEvidence(
        bridgeProjectBykcChosen(
          r.data.courses.map(bridgeCachedBykcChosen).toList(growable: false),
          bridgeToConnectionMode(r.sourceRoute),
          persisted: true,
        ),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.cgyyOrders:
      final r = await client.readCgyyOrdersCached(page: 0, size: 20);
      if (r == null) return null;
      return _withEvidence(
        bridgeMapCgyyOrdersResult(
          bridgeCachedCgyyOrdersPage(r.data),
          bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.signinToday:
      return _readLocalSignin(client, accountId: accountId);
    case CoreSlotId.campusProfile:
      final r = await client.readProfileCached();
      return r == null
          ? null
          : bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
    case CoreSlotId.portalIdentity:
      final r = await client.readCampusCached(
        query: BridgeCampusCacheQuery.profile,
      );
      final profile = r?.data.profile;
      return profile == null ? null : mapBridgePortalIdentity(profile);
    case CoreSlotId.campusMetrics:
      final r = await client.readCampusCached(
        query: BridgeCampusCacheQuery.metrics,
      );
      final metrics = r?.data.metrics;
      return metrics == null ? null : mapBridgeCampusMetrics(metrics);
    case CoreSlotId.networkUsage:
      final r = await client.readCampusCached(
        query: BridgeCampusCacheQuery.networkUsage,
      );
      final usage = r?.data.networkUsage;
      return usage == null ? null : mapBridgeNetworkUsage(usage);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
    case CoreSlotId.spocCourses:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<Object?> _readLocalEvaluation(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.readEvaluationCached();
  if (r == null) return null;
  final res = BridgeEvaluationCoursesResponse(
    failedScopes: r.data.failedScopes,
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
  return _withEvidence(
    bridgeMapEvaluationResult(res, bridgeToConnectionMode(r.sourceRoute)),
    _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
  );
}

Future<Object?> _readLocalYgdk(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.readHomeYgdkCached();
  if (r == null) return null;
  final overview = BridgeYgdkOverview(
    complete: r.complete,
    retainedCounts: false,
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
  return _withEvidence(
    bridgeMapYgdkOverviewResult(
      overview,
      bridgeToConnectionMode(r.sourceRoute),
    ),
    _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
  );
}

Future<Object?> _readLocalSignin(
  BridgeClient client, {
  String accountId = '',
}) async {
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
  return _withEvidence(
    bridgeMapSigninHome(
      classes,
      const FeatureQuery(),
      bridgeToConnectionMode(r.sourceRoute),
      persisted: true,
    ),
    _persistedEvidence(
      r.fetchedAt.toInt(),
      r.complete,
      accountId,
      scopeDate: bridgeSigninCacheDate(r.date),
    ),
  );
}

Future<Object?> fetchLiveCoreSlot(
  BridgeClient client,
  CoreSlotId id, {
  bool forceRefresh = false,
  RequestCancellation? cancellation,
  String? scopeKey,
  String accountId = '',
}) async {
  if (cancellation?.isCancelled ?? false) return null;
  try {
    final result = await _fetchLiveCoreSlot(
      client,
      id,
      forceRefresh: forceRefresh,
      scopeKey: scopeKey,
      accountId: accountId,
    );
    return (cancellation?.isCancelled ?? false) ? null : result;
  } on Object {
    if (cancellation?.isCancelled ?? false) return null;
    rethrow;
  }
}

Future<Object?> _fetchLiveCoreSlot(
  BridgeClient client,
  CoreSlotId id, {
  bool forceRefresh = false,
  String? scopeKey,
  String accountId = '',
}) {
  switch (id) {
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleSlot(client, id, accountId: accountId);
    case CoreSlotId.examTerms:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
      return _fetchCoreAcademicSlot(
        client,
        id,
        forceRefresh: forceRefresh,
        scopeKey: scopeKey,
      );
    case CoreSlotId.spocCourses:
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.portalIdentity:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.networkUsage:
      return _fetchCoreServiceSlot(
        client,
        id,
        forceRefresh: forceRefresh,
        accountId: accountId,
      );
    case CoreSlotId.homeTodos:
      return Future<Object?>.value();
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
      final date = homeDateKey(homeCampusTime(DateTime.now()));
      final r = await client.scheduleToday();
      return bridgeTodayResult(
        r.data,
        evidence: DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: true,
          savedForOffline: true,
          accountId: accountId,
          scopeDate: date,
        ),
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleTerms:
      final r = await client.scheduleTerms();
      return _termsResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _resolveCurrentTerm(client);
      if (term == null) throw _unresolvedTerm;
      final r = await client.scheduleWeeks(term: term);
      return bridgeWeeksResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleWeek(client, accountId: accountId);
    case CoreSlotId.spocAssignments:
    case CoreSlotId.spocCourses:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.portalIdentity:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.networkUsage:
    case CoreSlotId.examTerms:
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
  required String accountId,
}) async {
  switch (id) {
    case CoreSlotId.spocCourses:
      return (await BridgeSpocFilesService(client).courses()).data;
    case CoreSlotId.spocAssignments:
      return bridgeFetchHomeSpoc(client, accountId);
    case CoreSlotId.judgeSummaries:
      final r = await client.scanJudge(
        includeExpired: false,
        forceRefresh: forceRefresh,
      );
      return projectJudgeScan(r, includeExpired: false);
    case CoreSlotId.evaluation:
      final r = await client.scanEvaluation();
      return bridgeOnlineRead(
        bridgeMapEvaluationResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.failedScopes.isEmpty,
        accountId: accountId,
      );
    case CoreSlotId.ygdk:
      final r = await client.ygdkOverview();
      return bridgeOnlineRead(
        bridgeMapYgdkOverviewResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.complete,
        mixed: r.data.retainedCounts,
        accountId: accountId,
      );
    case CoreSlotId.bykcChosen:
      final r = await client.bykcChosenCourses();
      return bridgeProjectBykcChosen(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.cgyyOrders:
      final r = await client.cgyyOrders(page: 0, size: 20);
      return bridgeOnlineRead(
        bridgeMapCgyyOrdersResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.complete,
        accountId: accountId,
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
    case CoreSlotId.portalIdentity:
      return mapBridgePortalIdentity((await client.portalProfile()).data);
    case CoreSlotId.campusMetrics:
      final r = await client.campusMetrics();
      return mapBridgeCampusMetrics(r.data);
    case CoreSlotId.networkUsage:
      return mapBridgeNetworkUsage((await client.networkUsage()).data);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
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
  if (term == null) throw _unresolvedTerm;
  final cachedWeeks = await client.readAcademicWeeksCached(term: term);
  final weeks = (cachedWeeks != null && cachedWeeks.data.isNotEmpty)
      ? cachedWeeks.data
      : (await client.scheduleWeeks(term: term)).data;
  final weekNum = _pickCurrentWeekNumber(weeks) ?? 1;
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
  CoreSlotId id, {
  bool forceRefresh = false,
  String? scopeKey,
}) async {
  switch (id) {
    case CoreSlotId.examTerms:
      final r = await client.examTerms();
      return _termsResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.exams:
      final term = await _resolveCurrentExamTerm(client);
      if (term == null) throw _unresolvedTerm;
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
      final term = (scopeKey != null && scopeKey.trim().isNotEmpty)
          ? scopeKey.trim()
          : await _resolveCurrentTerm(client);
      if (term == null) return const <CourseHubWeek>[];
      if (!forceRefresh) {
        final cached = await client.readCourseHubScheduleCached(term: term);
        if (cached.isNotEmpty) return _mapCourseHubWeeks(cached);
      }
      final res = await client.scanScheduleImport(term: term);
      return _mapCourseHubWeeks(res.weeks);
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.spocAssignments:
    case CoreSlotId.spocCourses:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.campusProfile:
    case CoreSlotId.portalIdentity:
    case CoreSlotId.campusMetrics:
    case CoreSlotId.networkUsage:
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

Future<String?> _resolveCurrentExamTerm(BridgeClient client) async {
  final examTerms = await client.readExamTermsCached();
  final cachedExam =
      examTerms?.data.where((t) => t.selected).firstOrNull?.itemCode ??
      examTerms?.data.firstOrNull?.itemCode;
  if (cachedExam != null) return cachedExam;
  final cachedAcademic = await _currentCachedTermCode(client);
  if (cachedAcademic != null) return cachedAcademic;
  final terms = (await client.examTerms()).data;
  return terms.where((t) => t.selected).firstOrNull?.itemCode ??
      terms.firstOrNull?.itemCode;
}

Future<String?> _resolveCurrentTerm(BridgeClient client) async {
  final cached = await _currentCachedTermCode(client);
  if (cached != null) return cached;
  final terms = (await client.scheduleTerms()).data;
  return terms.where((t) => t.selected).firstOrNull?.itemCode ??
      terms.firstOrNull?.itemCode;
}

DataEvidence _persistedEvidence(
  int fetchedAtSeconds,
  bool complete,
  String accountId, {
  String? scopeDate,
}) => DataEvidence(
  origin: DataOrigin.persisted,
  fetchedAt: bridgeCacheTime(fetchedAtSeconds),
  complete: complete,
  savedForOffline: true,
  accountId: accountId,
  scopeDate: scopeDate,
);

FeatureResult _withEvidence(FeatureResult res, DataEvidence evidence) {
  if (res.isEmpty) {
    return FeatureResult.empty(
      overview: res.overview,
      resolvedRoute: res.resolvedRoute,
      pagination: res.pagination,
      evidence: evidence,
    );
  }
  if (res.error != null) {
    return FeatureResult.partial(
      error: res.error!,
      summary: res.summary,
      overview: res.overview,
      details: res.details,
      resolvedRoute: res.resolvedRoute,
      pagination: res.pagination,
      evidence: evidence,
    );
  }
  return FeatureResult.success(
    summary: res.summary,
    overview: res.overview,
    details: res.details,
    resolvedRoute: res.resolvedRoute,
    pagination: res.pagination,
    evidence: evidence,
  );
}

int? _pickCurrentWeekNumber(List<BridgeWeek> weeks) {
  if (weeks.isEmpty) return null;
  final today = homeDateKey(homeCampusTime(DateTime.now()));
  for (final w in weeks) {
    if (w.startDate.isNotEmpty &&
        w.endDate.isNotEmpty &&
        today.compareTo(w.startDate) >= 0 &&
        today.compareTo(w.endDate) <= 0) {
      return w.serialNumber;
    }
  }
  return weeks.where((w) => w.curWeek).firstOrNull?.serialNumber;
}

Future<Object?> _readLocalScheduleWeek(
  BridgeClient client, {
  String accountId = '',
}) async {
  final term = await _currentCachedTermCode(client);
  if (term == null) return null;
  final weeks = await client.readAcademicWeeksCached(term: term);
  final weekNum = _pickCurrentWeekNumber(weeks?.data ?? const []);
  if (weekNum == null) return null;
  final r = await client.readAcademicWeekCached(term: term, week: weekNum);
  if (r == null) return null;
  return bridgeWeekResult(
    r.data,
    bridgeCacheTime(r.fetchedAt.toInt()),
    r.complete,
    true,
    persistedOrigin: true,
    route: bridgeToConnectionMode(r.sourceRoute),
    accountId: accountId,
  );
}

Future<Object?> _readLocalExams(
  BridgeClient client, {
  String accountId = '',
}) async {
  final terms = await client.readExamTermsCached();
  final term =
      terms?.data.where((t) => t.selected).firstOrNull?.itemCode ??
      terms?.data.firstOrNull?.itemCode ??
      await _currentCachedTermCode(client);
  if (term == null) return null;
  final r = await client.readAcademicExamsCached(term: term);
  if (r == null) return null;
  return _withEvidence(
    bridgeExamsResult(r.data, term, bridgeToConnectionMode(r.sourceRoute)),
    _persistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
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
  bool persistedOrigin = false,
  ConnectionMode? route,
  String accountId = '',
}) {
  final details = [
    for (final c in week.arrangedList) bridgeMapScheduleCourseDetail(c),
  ];
  final overview = bridgeScheduleOverview(week, details);
  final evidence = DataEvidence(
    origin: persistedOrigin ? DataOrigin.persisted : DataOrigin.online,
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
  final resolvedTerm = data.termCode.trim().isNotEmpty
      ? data.termCode.trim()
      : term;
  final overview = GradesTermOverview(
    requestTerm: term,
    termCode: resolvedTerm,
    grades: grades,
    statistics: bridgeGradeStatistics(data.statistics),
  );
  return bridgeOnlineRead(
    projectGrades(overview, FeatureQueryView.summary, route),
    complete: data.complete,
  );
}

const _unresolvedTerm = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '无法确认学期',
  message: '暂时无法确认当前学期，请刷新后重试。',
  retryable: true,
);
