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
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalCoreSlot(
  BridgeOfflineCache cache,
  CoreSlotId id, {
  String? activeTerm,
  String accountId = '',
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
        cache,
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
      return _readLocalServiceSlot(cache, id);
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return Future<Object?>.value();
  }
}

Future<Object?> _readLocalAcademicSlot(
  BridgeOfflineCache cache,
  CoreSlotId id, {
  String? activeTerm,
  String accountId = '',
}) async {
  const route = BridgeConnectionMode.direct;
  switch (id) {
    case CoreSlotId.scheduleToday:
      final r = await cache.readToday(route: route);
      if (r == null) return null;
      return _todayResult(
        r.data,
        bridgeCacheTime(r.fetchedAt.toInt()),
        r.complete,
        true,
        accountId: accountId,
      );
    case CoreSlotId.scheduleTerms:
      final r = await cache.readAcademicTerms(route: route);
      return r == null ? null : _termsResult(r.data);
    case CoreSlotId.scheduleWeeks:
      final term = activeTerm ?? await _currentTermCode(cache);
      if (term == null) return null;
      final r = await cache.readAcademicWeeks(route: route, term: term);
      return r == null ? null : bridgeWeeksResult(r.data);
    case CoreSlotId.scheduleWeek:
      final term = activeTerm ?? await _currentTermCode(cache);
      if (term == null) return null;
      final weeks = await cache.readAcademicWeeks(route: route, term: term);
      final weekNum = weeks?.data
          .where((w) => w.curWeek)
          .firstOrNull
          ?.serialNumber;
      if (weekNum == null) return null;
      final r = await cache.readAcademicWeek(
        route: route,
        term: term,
        week: weekNum,
      );
      if (r == null) return null;
      return bridgeWeekResult(
        r.data,
        bridgeCacheTime(r.fetchedAt.toInt()),
        r.complete,
        true,
        accountId: accountId,
      );
    case CoreSlotId.exams:
      final terms = await cache.readExamTerms(route: route);
      final term = terms?.data.where((t) => t.selected).firstOrNull?.itemCode;
      if (term == null) return null;
      final r = await cache.readAcademicExams(route: route, term: term);
      return r == null
          ? null
          : bridgeExamsResult(r.data, term, ConnectionMode.direct);
    case CoreSlotId.grades:
      final term = activeTerm ?? await _currentTermCode(cache);
      if (term == null) return null;
      final r = await cache.readAcademicGrades(route: route, term: term);
      return r == null
          ? null
          : bridgeGradesResult(r.data, term, ConnectionMode.direct);
    case CoreSlotId.importedSchedule:
      final term = activeTerm ?? await _currentTermCode(cache);
      if (term == null) return null;
      final weeks = await cache.courseHubSchedule(route: route, term: term);
      return [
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
  BridgeOfflineCache cache,
  CoreSlotId id,
) async {
  const route = BridgeConnectionMode.direct;
  switch (id) {
    case CoreSlotId.spocAssignments:
      final r = await cache.readHomeSpoc(route: route);
      return r == null
          ? null
          : bridgeMapSpocHome(r.data, ConnectionMode.direct);
    case CoreSlotId.judgeSummaries:
      final r = await cache.readJudge(route: route, includeExpired: false);
      if (r == null) return null;
      final details = bridgeJudgeSummaryDetails(r.data, includeExpired: false);
      return bridgeCountResult(
        details.length,
        '项希冀作业',
        details: details,
        resolvedRoute: ConnectionMode.direct,
      );
    case CoreSlotId.evaluation:
      return _readLocalEvaluation(cache, route);
    case CoreSlotId.ygdk:
      return _readLocalYgdk(cache, route);
    case CoreSlotId.bykcChosen:
      final r = await cache.readBykcChosen(route: route);
      if (r == null) return null;
      return bridgeProjectBykcChosen(
        r.data.courses.map(bridgeCachedBykcChosen).toList(growable: false),
        ConnectionMode.direct,
        persisted: true,
      );
    case CoreSlotId.cgyyOrders:
      final r = await cache.readCgyyOrders(route: route, page: 0, size: 20);
      if (r == null) return null;
      return bridgeMapCgyyOrdersResult(
        bridgeCachedCgyyOrdersPage(r.data),
        ConnectionMode.direct,
      );
    case CoreSlotId.signinToday:
      return _readLocalSignin(cache, route);
    case CoreSlotId.campusProfile:
      final r = await cache.readProfile(route: route);
      return r == null
          ? null
          : bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
    case CoreSlotId.campusMetrics:
      final r = await cache.readCampus(
        route: route,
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

Future<Object?> _readLocalEvaluation(
  BridgeOfflineCache cache,
  BridgeConnectionMode route,
) async {
  final r = await cache.readEvaluation(route: route);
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
  return bridgeMapEvaluationResult(res, ConnectionMode.direct);
}

Future<Object?> _readLocalYgdk(
  BridgeOfflineCache cache,
  BridgeConnectionMode route,
) async {
  final r = await cache.readHomeYgdk(route: route);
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
  return bridgeMapYgdkOverviewResult(overview, ConnectionMode.direct);
}

Future<Object?> _readLocalSignin(
  BridgeOfflineCache cache,
  BridgeConnectionMode route,
) async {
  final r = await cache.readHomeSignin(route: route);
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
    ConnectionMode.direct,
    persisted: true,
  );
}

Future<Object?> fetchLiveCoreSlot(
  BridgeClient client,
  BridgeOfflineCache? cache,
  CoreSlotId id, {
  bool forceRefresh = false,
  RequestCancellation? cancellation,
  String accountId = '',
}) {
  switch (id) {
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleSlot(client, cache, id, accountId: accountId);
    case CoreSlotId.exams:
    case CoreSlotId.grades:
    case CoreSlotId.importedSchedule:
      return _fetchCoreAcademicSlot(
        client,
        cache,
        id,
        cancellation: cancellation,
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
      return _fetchCoreServiceSlot(
        client,
        cache,
        id,
        forceRefresh: forceRefresh,
        cancellation: cancellation,
      );
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return Future<Object?>.value();
  }
}

Future<Object?> _fetchCoreScheduleSlot(
  BridgeClient client,
  BridgeOfflineCache? cache,
  CoreSlotId id, {
  String accountId = '',
}) async {
  switch (id) {
    case CoreSlotId.scheduleToday:
      if (cache != null) {
        final r = await client.scheduleTodayCached(cache: cache);
        return _todayResult(
          r.result.data,
          bridgeCacheTime(r.fetchedAt.toInt()),
          true,
          r.saveError == null,
          route: bridgeToConnectionMode(r.result.route.resolvedRoute),
          accountId: accountId,
        );
      }
      final r = await client.scheduleToday();
      return _todayResult(
        r.data,
        DateTime.now(),
        true,
        false,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
        accountId: accountId,
      );
    case CoreSlotId.scheduleTerms:
      if (cache != null) {
        final r = await client.academicTermsCached(cache: cache);
        return _termsResult(
          r.result.data,
          route: bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.scheduleTerms();
      return _termsResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _resolveCurrentTerm(client, cache);
      if (term == null) return const FeatureResult.empty();
      if (cache != null) {
        final r = await client.academicWeeksCached(cache: cache, term: term);
        return bridgeWeeksResult(
          r.result.data,
          route: bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.scheduleWeeks(term: term);
      return bridgeWeeksResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleWeek(client, cache, accountId: accountId);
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
  BridgeOfflineCache? cache,
  CoreSlotId id, {
  required bool forceRefresh,
  RequestCancellation? cancellation,
}) async {
  switch (id) {
    case CoreSlotId.spocAssignments:
      return _scanSpoc(client, cache, cancellation);
    case CoreSlotId.judgeSummaries:
      return _scanJudge(client, cache, forceRefresh, cancellation);
    case CoreSlotId.evaluation:
      return _scanEvaluation(client, cache, cancellation);
    case CoreSlotId.ygdk:
      if (cache != null) {
        final r = await client.homeYgdkCached(cache: cache);
        return bridgeMapYgdkOverviewResult(
          r.result.data,
          bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.ygdkOverview();
      return bridgeMapYgdkOverviewResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.bykcChosen:
      if (cache != null) {
        final r = await client.bykcChosenCached(cache: cache);
        return bridgeProjectBykcChosen(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        );
      }
      final r = await client.bykcChosenCourses();
      return bridgeProjectBykcChosen(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.cgyyOrders:
      if (cache != null) {
        final r = await client.cgyyOrdersCached(
          cache: cache,
          page: 0,
          size: 20,
        );
        return bridgeMapCgyyOrdersResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        );
      }
      final r = await client.cgyyOrders(page: 0, size: 20);
      return bridgeMapCgyyOrdersResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.signinToday:
      if (cache != null) {
        final r = await client.homeSigninCached(cache: cache);
        return bridgeMapSigninHome(
          r.result.data,
          const FeatureQuery(),
          bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.signinToday();
      return bridgeMapSigninHome(
        r.data,
        const FeatureQuery(),
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.campusProfile:
    case CoreSlotId.campusMetrics:
      return _fetchCoreCampus(client, cache, id);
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
  BridgeClient client,
  BridgeOfflineCache? cache, {
  String accountId = '',
}) async {
  final term = await _resolveCurrentTerm(client, cache);
  if (term == null) return const FeatureResult.empty();
  final weeksRes = cache != null
      ? (await client.academicWeeksCached(cache: cache, term: term)).result
      : await client.scheduleWeeks(term: term);
  final weekNum =
      weeksRes.data.where((w) => w.curWeek).firstOrNull?.serialNumber ?? 1;
  if (cache != null) {
    final r = await client.academicWeekCached(
      cache: cache,
      term: term,
      week: weekNum,
    );
    return bridgeWeekResult(
      r.result.data,
      bridgeCacheTime(r.fetchedAt.toInt()),
      r.complete,
      r.saveError == null,
      route: bridgeToConnectionMode(r.result.route.resolvedRoute),
      accountId: accountId,
    );
  }
  final r = await client.scheduleWeek(term: term, week: weekNum);
  return bridgeWeekResult(
    r.data,
    DateTime.now(),
    true,
    false,
    route: bridgeToConnectionMode(r.route.resolvedRoute),
    accountId: accountId,
  );
}

Future<Object?> _fetchCoreCampus(
  BridgeClient client,
  BridgeOfflineCache? cache,
  CoreSlotId id,
) async {
  if (id == CoreSlotId.campusProfile) {
    if (cache != null) {
      final r = await client.userInfoCached(cache: cache);
      return bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
    }
    final r = await client.userInfo();
    return bridgeProfileSummary(r.data, allowSchoolIdIdentity: true);
  }
  if (cache != null) {
    final r = await client.campusCached(
      cache: cache,
      query: BridgeCampusCacheQuery.metrics,
    );
    return r.data.metrics == null
        ? null
        : mapBridgeCampusMetrics(r.data.metrics!);
  }
  final r = await client.campusMetrics();
  return mapBridgeCampusMetrics(r.data);
}

Future<Object?> _fetchCoreAcademicSlot(
  BridgeClient client,
  BridgeOfflineCache? cache,
  CoreSlotId id, {
  RequestCancellation? cancellation,
}) async {
  switch (id) {
    case CoreSlotId.exams:
      final terms = cache != null
          ? (await client.examTermsCached(cache: cache)).result.data
          : (await client.examTerms()).data;
      final term =
          terms.where((t) => t.selected).firstOrNull?.itemCode ??
          terms.firstOrNull?.itemCode;
      if (term == null) return const FeatureResult.empty();
      if (cache != null) {
        final r = await client.academicExamsCached(cache: cache, term: term);
        return bridgeExamsResult(
          r.result.data,
          term,
          bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.examArrangement(term: term);
      return bridgeExamsResult(
        r.data,
        term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.grades:
      final term = await _resolveCurrentTerm(client, cache);
      if (term == null) return const FeatureResult.empty();
      if (cache != null) {
        final r = await client.academicGradesCached(cache: cache, term: term);
        return bridgeGradesResult(
          r.result.data,
          term,
          bridgeToConnectionMode(r.result.route.resolvedRoute),
        );
      }
      final r = await client.grades(term: term);
      return bridgeGradesResult(
        r.data,
        term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.importedSchedule:
      final term = await _resolveCurrentTerm(client, cache);
      if (term == null || cache == null) return const <CourseHubWeek>[];
      final task = await client.beginScheduleImport(cache: cache, term: term);
      cancellation?.addListener(task.cancel);
      while (true) {
        if (cancellation?.isCancelled == true) break;
        final step = await client.nextScheduleImport(task: task);
        if (step.finished) break;
      }
      final weeks = await cache.courseHubSchedule(
        route: BridgeConnectionMode.direct,
        term: term,
      );
      return [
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

Future<FeatureResult> _scanSpoc(
  BridgeClient client,
  BridgeOfflineCache? cache,
  RequestCancellation? cancellation,
) async {
  final scan = cache != null
      ? await client.beginSpocScan(cache: cache)
      : await client.beginSpocOnline();
  cancellation?.addListener(scan.cancel);
  BridgeSpocScanBatch? last;
  while (true) {
    if (cancellation?.isCancelled == true) break;
    last = await client.nextSpocScan(task: scan);
    if (last.finished) break;
  }
  if (last == null) return const FeatureResult.empty();
  return bridgeMapSpocHome(
    last.result.data,
    bridgeToConnectionMode(last.result.route.resolvedRoute),
  );
}

Future<FeatureResult> _scanJudge(
  BridgeClient client,
  BridgeOfflineCache? cache,
  bool forceRefresh,
  RequestCancellation? cancellation,
) async {
  if (cache == null) {
    final r = await client.judgeAssignments(includeExpired: false);
    final details = bridgeJudgeSummaryDetails(r.data, includeExpired: false);
    return bridgeCountResult(
      details.length,
      '项希冀作业',
      details: details,
      resolvedRoute: bridgeToConnectionMode(r.route.resolvedRoute),
    );
  }
  final task = await client.beginJudgeRefresh(
    cache: cache,
    options: BridgeJudgeRefreshOptions(
      includeExpired: false,
      fullRefresh: forceRefresh,
      refreshIndices: forceRefresh,
      detailRefresh: forceRefresh
          ? BridgeJudgeDetailRefresh.refreshActive
          : BridgeJudgeDetailRefresh.reuseFresh,
    ),
  );
  cancellation?.addListener(task.cancel);
  BridgeJudgeProgress? last;
  while (true) {
    if (cancellation?.isCancelled == true) break;
    last = await client.nextJudgeRefresh(task: task);
    if (last.batch.finished) break;
  }
  if (last == null) return const FeatureResult.empty();
  final details = bridgeJudgeSummaryDetails(
    last.summaries,
    includeExpired: false,
  );
  return bridgeCountResult(
    details.length,
    '项希冀作业',
    details: details,
    resolvedRoute: bridgeToConnectionMode(last.batch.route.resolvedRoute),
  );
}

Future<FeatureResult> _scanEvaluation(
  BridgeClient client,
  BridgeOfflineCache? cache,
  RequestCancellation? cancellation,
) async {
  final scan = cache != null
      ? await client.beginEvaluationScan(cache: cache)
      : await client.beginEvaluationOnline();
  cancellation?.addListener(scan.cancel);
  BridgeEvaluationScanBatch? last;
  while (true) {
    if (cancellation?.isCancelled == true) break;
    last = await client.nextEvaluationScan(task: scan);
    if (last.finished) break;
  }
  if (last == null) return const FeatureResult.empty();
  return bridgeMapEvaluationResult(
    last.refresh.data,
    bridgeToConnectionMode(last.refresh.route.resolvedRoute),
  );
}

Future<String?> _currentTermCode(BridgeOfflineCache cache) async {
  final terms = await cache.readAcademicTerms(
    route: BridgeConnectionMode.direct,
  );
  return terms?.data.where((t) => t.selected).firstOrNull?.itemCode ??
      terms?.data.firstOrNull?.itemCode;
}

Future<String?> _resolveCurrentTerm(
  BridgeClient client,
  BridgeOfflineCache? cache,
) async {
  if (cache != null) {
    final cached = await _currentTermCode(cache);
    if (cached != null) return cached;
  }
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
