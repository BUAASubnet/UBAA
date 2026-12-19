import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'live_bridge_dynamic_local.dart';
import 'live_bridge_dynamic_reads.dart';
import 'features/academic/projection.dart';
import 'features/bykc/projection.dart';
import 'features/campus_ihome_finance.dart';
import 'features/evaluation/projection.dart';
import 'features/schedule/today_result.dart';
import 'features/signin/projection.dart';
import 'features/spoc/files.dart';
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
}) async {
  Future<Object?> read(DynamicResourceKey key) =>
      readLiveLocalDynamicSlot(client, key, accountId: accountId);
  switch (id) {
    case CoreSlotId.scheduleToday:
      return _readLocalToday(client, accountId);
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
      final r = id == CoreSlotId.scheduleTerms
          ? await client.readAcademicTermsCached()
          : await client.readExamTermsCached();
      if (r == null) return null;
      return bridgeWithEvidence(
        _termsResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _currentCachedTermCode(client);
      if (term == null) return null;
      return read(ScheduleWeeksKey(term));
    case CoreSlotId.scheduleWeek:
      return _readLocalScheduleWeek(client, accountId: accountId);
    case CoreSlotId.exams:
      return _readLocalExams(client, accountId: accountId);
    case CoreSlotId.grades:
      final term = await _currentCachedTermCode(client);
      if (term == null) return null;
      return read(GradesTermKey(term));
    case CoreSlotId.importedSchedule:
      final term = scopeKey ?? await _currentCachedTermCode(client);
      if (term == null) return null;
      final weeks = await client.readCourseHubScheduleCached(term: term);
      if (weeks.isEmpty) return null;
      return _mapCourseHubWeeks(weeks);
    case CoreSlotId.spocAssignments:
      final r = await client.readHomeSpocCached();
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeMapSpocHome(r.data, bridgeToConnectionMode(r.sourceRoute)),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.judgeSummaries:
      return read(const JudgeSummariesKey(includeExpired: false));
    case CoreSlotId.evaluation:
      return _readLocalEvaluation(client, accountId: accountId);
    case CoreSlotId.ygdk:
      return _readLocalYgdk(client, accountId: accountId);
    case CoreSlotId.bykcChosen:
      final r = await client.readBykcChosenCached();
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeProjectCachedBykcChosen(
          r.data.courses,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CoreSlotId.cgyyOrders:
      return read(const CgyyOrdersKey());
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
  return bridgeWithEvidence(
    bridgeMapCachedEvaluation(r.data, bridgeToConnectionMode(r.sourceRoute)),
    bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
  );
}

Future<Object?> _readLocalYgdk(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.readHomeYgdkCached();
  if (r == null) return null;
  return bridgeWithEvidence(
    bridgeMapCachedYgdkOverview(r.data, bridgeToConnectionMode(r.sourceRoute)),
    bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
  );
}

Future<Object?> _readLocalSignin(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.readHomeSigninCached();
  if (r == null) return null;
  return bridgeWithEvidence(
    bridgeMapCachedSignin(r.data, bridgeToConnectionMode(r.sourceRoute)),
    bridgePersistedEvidence(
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
  String? scopeKey,
  String accountId = '',
}) async {
  Future<Object?> fetch(DynamicResourceKey key) => fetchLiveDynamicSlot(
    client,
    key,
    accountId: accountId,
    forceRefresh: forceRefresh,
  );
  switch (id) {
    case CoreSlotId.scheduleToday:
      return _fetchToday(client, accountId);
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
      final r = id == CoreSlotId.scheduleTerms
          ? await client.scheduleTerms()
          : await client.examTerms();
      return _termsResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CoreSlotId.scheduleWeeks:
      final term = await _resolveCurrentTerm(client);
      if (term == null) throw _unresolvedTerm;
      return fetch(ScheduleWeeksKey(term));
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleWeek(client, accountId: accountId);
    case CoreSlotId.exams:
      final term = await _resolveCurrentExamTerm(client);
      if (term == null) throw _unresolvedTerm;
      return fetch(ExamArrangementKey(term));
    case CoreSlotId.grades:
      final term = await _resolveCurrentTerm(client);
      if (term == null) return const FeatureResult.empty();
      return fetch(GradesTermKey(term));
    case CoreSlotId.importedSchedule:
      return _fetchImportedSchedule(client, scopeKey, forceRefresh);
    case CoreSlotId.spocCourses:
      return (await BridgeSpocFilesService(client).courses()).data;
    case CoreSlotId.spocAssignments:
      return bridgeFetchHomeSpoc(client, accountId);
    case CoreSlotId.judgeSummaries:
      return fetch(const JudgeSummariesKey(includeExpired: false));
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
      return fetch(const CgyyOrdersKey());
    case CoreSlotId.signinToday:
      final r = await client.signinToday();
      return bridgeMapSigninHome(
        r.data,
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
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<FeatureResult?> _readLocalToday(
  BridgeClient client,
  String accountId,
) async {
  final r = await client.readTodayCached();
  if (r == null) return null;
  return bridgeTodayResult(
    r.data,
    evidence: bridgePersistedEvidence(
      r.fetchedAt.toInt(),
      r.complete,
      accountId,
      scopeDate: r.date,
    ),
    route: bridgeToConnectionMode(r.sourceRoute),
  );
}

Future<FeatureResult> _fetchToday(BridgeClient client, String accountId) async {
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
}

Future<List<CourseHubWeek>> _fetchImportedSchedule(
  BridgeClient client,
  String? scopeKey,
  bool forceRefresh,
) async {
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
  return fetchLiveDynamicSlot(
    client,
    ScheduleWeekKey(term: term, week: weekNum),
    accountId: accountId,
  );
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

String? _selectedTerm(List<BridgeTerm>? terms) =>
    terms?.where((term) => term.selected).firstOrNull?.itemCode ??
    terms?.firstOrNull?.itemCode;

Future<String?> _currentCachedTermCode(BridgeClient client) async {
  final terms = await client.readAcademicTermsCached();
  return _selectedTerm(terms?.data);
}

Future<String?> _resolveCurrentExamTerm(BridgeClient client) async {
  final examTerms = await client.readExamTermsCached();
  final cachedExam = _selectedTerm(examTerms?.data);
  if (cachedExam != null) return cachedExam;
  final cachedAcademic = await _currentCachedTermCode(client);
  if (cachedAcademic != null) return cachedAcademic;
  final terms = (await client.examTerms()).data;
  return _selectedTerm(terms);
}

Future<String?> _resolveCurrentTerm(BridgeClient client) async {
  final cached = await _currentCachedTermCode(client);
  if (cached != null) return cached;
  final terms = (await client.scheduleTerms()).data;
  return _selectedTerm(terms);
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
  return readLiveLocalDynamicSlot(
    client,
    ScheduleWeekKey(term: term, week: weekNum),
    accountId: accountId,
  );
}

Future<Object?> _readLocalExams(
  BridgeClient client, {
  String accountId = '',
}) async {
  final terms = await client.readExamTermsCached();
  final term =
      _selectedTerm(terms?.data) ?? await _currentCachedTermCode(client);
  if (term == null) return null;
  return readLiveLocalDynamicSlot(
    client,
    ExamArrangementKey(term),
    accountId: accountId,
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

const _unresolvedTerm = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '无法确认学期',
  message: '暂时无法确认当前学期，请刷新后重试。',
  retryable: true,
);
