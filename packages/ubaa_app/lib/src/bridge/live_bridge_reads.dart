import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'features/spoc/files.dart';
import 'features/spoc/home_read.dart';
import 'live_bridge_dynamic_local.dart';
import 'live_bridge_dynamic_reads.dart';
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
      final r = await client.academicTerms(
        kind: BridgeTermDomain.schedule,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<List<Term>>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case CoreSlotId.examTerms:
      final r = await client.academicTerms(
        kind: BridgeTermDomain.exam,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<List<Term>>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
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
      return weeks;
    case CoreSlotId.spocAssignments:
      final r = await client.spocAssignments(mode: BridgeReadMode.cached);
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<SpocAssignments>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
        partialError: meta.complete
            ? null
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              ),
      );
    case CoreSlotId.judgeSummaries:
      return read(const JudgeSummariesKey(includeExpired: false));
    case CoreSlotId.evaluation:
      return _readLocalEvaluation(client, accountId: accountId);
    case CoreSlotId.ygdk:
      return _readLocalYgdk(client, accountId: accountId);
    case CoreSlotId.bykcChosen:
      return _readLocalBykcChosen(client, accountId: accountId);
    case CoreSlotId.cgyyOrders:
      return read(const CgyyOrdersKey());
    case CoreSlotId.signinToday:
      return _readLocalSignin(client, accountId: accountId);
    case CoreSlotId.campusProfile:
      final r = await client.userProfile(mode: BridgeReadMode.cached);
      return r == null
          ? null
          : bridgeProfileSummary(r.$1, allowSchoolIdIdentity: true);
    case CoreSlotId.portalIdentity:
      final r = await client.portalProfile(mode: BridgeReadMode.cached);
      return r?.$1;
    case CoreSlotId.campusMetrics:
      final r = await client.campusMetrics(mode: BridgeReadMode.cached);
      return r == null ? null : mapBridgeCampusMetrics(r.$1);
    case CoreSlotId.networkUsage:
      final r = await client.networkUsage(mode: BridgeReadMode.cached);
      return r?.$1;
    case CoreSlotId.spocCourses:
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<ReadResult<EvaluationCoursesResponse>?> _readLocalEvaluation(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.evaluationCourses(mode: BridgeReadMode.cached);
  if (r == null) return null;
  final (data, meta) = r;
  return ReadResult<EvaluationCoursesResponse>(
    data: data,
    resolvedRoute: meta.route,
    evidence: bridgePersistedEvidence(
      meta.fetchedAt ?? 0,
      meta.complete && data.failedScopes.isEmpty,
      accountId,
    ),
    partialError: data.failedScopes.isNotEmpty
        ? UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            title: '评教课程不完整',
            message: '未能核实的范围：${data.failedScopes.join('、')}。请刷新后重试。',
            retryable: true,
          )
        : null,
  );
}

Future<ReadResult<YgdkOverview>?> _readLocalYgdk(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.ygdkOverview(mode: BridgeReadMode.cached);
  if (r == null) return null;
  final (data, meta) = r;
  return ReadResult<YgdkOverview>(
    data: data,
    resolvedRoute: meta.route,
    evidence: bridgePersistedEvidence(
      meta.fetchedAt ?? 0,
      meta.complete,
      accountId,
    ),
  );
}

Future<ReadResult<List<BykcChosenCourse>>?> _readLocalBykcChosen(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.bykcChosenCourses(mode: BridgeReadMode.cached);
  if (r == null) return null;
  final (data, meta) = r;
  return ReadResult<List<BykcChosenCourse>>(
    data: data,
    resolvedRoute: meta.route,
    evidence: bridgePersistedEvidence(
      meta.fetchedAt ?? 0,
      meta.complete,
      accountId,
    ),
  );
}

Future<ReadResult<List<SigninClass>>?> _readLocalSignin(
  BridgeClient client, {
  String accountId = '',
}) async {
  final r = await client.signinToday(mode: BridgeReadMode.cached);
  if (r == null) return null;
  final (data, meta) = r;
  final fetchedAtSeconds = meta.fetchedAt ?? 0;
  return ReadResult<List<SigninClass>>(
    data: data,
    resolvedRoute: meta.route,
    evidence: bridgePersistedEvidence(
      fetchedAtSeconds,
      meta.complete,
      accountId,
      scopeDate: homeDateKey(homeCampusTime(bridgeCacheTime(fetchedAtSeconds))),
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
      final (data, meta) = bridgeRequireOnlineRead(
        await client.academicTerms(
          kind: BridgeTermDomain.schedule,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<List<Term>>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
        ),
      );
    case CoreSlotId.examTerms:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.academicTerms(
          kind: BridgeTermDomain.exam,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<List<Term>>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
        ),
      );
    case CoreSlotId.scheduleWeeks:
      final (term, termMeta) = await _resolveCurrentTerm(client);
      if (term == null) throw _unresolvedTerm;
      return mergeBridgeReadMeta(
        await fetch(ScheduleWeeksKey(term)) as ReadResult<List<Week>>,
        termMeta,
      );
    case CoreSlotId.scheduleWeek:
      return _fetchCoreScheduleWeek(client, accountId: accountId);
    case CoreSlotId.exams:
      final (term, termMeta) = await _resolveCurrentExamTerm(client);
      if (term == null) throw _unresolvedTerm;
      return mergeBridgeReadMeta(
        await fetch(ExamArrangementKey(term)) as ReadResult<ExamArrangement>,
        termMeta,
      );
    case CoreSlotId.grades:
      final (term, termMeta) = await _resolveCurrentTerm(client);
      if (term == null) {
        const empty = ReadResult<GradeData>(
          data: GradeData(termCode: '', grades: <Grade>[]),
        );
        return mergeBridgeReadMeta(empty, termMeta);
      }
      return mergeBridgeReadMeta(
        await fetch(GradesTermKey(term)) as ReadResult<GradeData>,
        termMeta,
      );
    case CoreSlotId.importedSchedule:
      return _fetchImportedSchedule(client, scopeKey, forceRefresh);
    case CoreSlotId.spocCourses:
      return BridgeSpocFilesService(client).courses();
    case CoreSlotId.spocAssignments:
      return bridgeFetchHomeSpoc(client, accountId);
    case CoreSlotId.judgeSummaries:
      return fetch(const JudgeSummariesKey(includeExpired: false));
    case CoreSlotId.evaluation:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.evaluationCourses(mode: BridgeReadMode.auto),
      );
      final complete =
          meta.complete &&
          meta.failedSubscopes.isEmpty &&
          data.failedScopes.isEmpty;
      return bridgeReadResult<EvaluationCoursesResponse>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: complete,
          savedForOffline: true,
        ),
        partialError: data.failedScopes.isNotEmpty
            ? UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '评教课程不完整',
                message: '未能核实的范围：${data.failedScopes.join('、')}。请刷新后重试。',
                retryable: true,
              )
            : !complete
            ? const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              )
            : null,
      );
    case CoreSlotId.ygdk:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.ygdkOverview(mode: BridgeReadMode.auto),
      );
      final complete = meta.complete && data.complete;
      return bridgeReadResult<YgdkOverview>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: data.retainedCounts ? DataOrigin.mixed : DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: complete,
          savedForOffline: false,
        ),
        partialError: complete
            ? null
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              ),
      );
    case CoreSlotId.bykcChosen:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.bykcChosenCourses(mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<List<BykcChosenCourse>>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
        ),
      );
    case CoreSlotId.cgyyOrders:
      return fetch(const CgyyOrdersKey());
    case CoreSlotId.signinToday:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.signinToday(mode: BridgeReadMode.auto),
      );
      final fetchedAt = DateTime.now();
      return bridgeReadResult<List<SigninClass>>(
        data,
        meta,
        evidence: DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: fetchedAt,
          complete: meta.complete,
          savedForOffline: true,
          accountId: accountId,
          scopeDate: homeDateKey(homeCampusTime(fetchedAt)),
        ),
      );
    case CoreSlotId.campusProfile:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.userProfile(mode: BridgeReadMode.auto),
      );
      final summary = bridgeProfileSummary(data, allowSchoolIdIdentity: true);
      return summary == null
          ? null
          : bridgeReadResult<UserSummary>(summary, meta);
    case CoreSlotId.portalIdentity:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.portalProfile(mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<PortalProfile>(data, meta);
    case CoreSlotId.campusMetrics:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.campusMetrics(mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<CampusMetrics>(
        mapBridgeCampusMetrics(data),
        meta,
      );
    case CoreSlotId.networkUsage:
      final (data, meta) = bridgeRequireOnlineRead(
        await client.networkUsage(mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<NetworkUsage>(data, meta);
    case CoreSlotId.homeTodos:
    case CoreSlotId.courseHub:
      return null;
  }
}

Future<ReadResult<BridgeTodaySchedule>?> _readLocalToday(
  BridgeClient client,
  String accountId,
) async {
  final r = await client.scheduleToday(mode: BridgeReadMode.cached);
  if (r == null) return null;
  final (data, meta) = r;
  final evidence = bridgePersistedEvidence(
    meta.fetchedAt ?? 0,
    meta.complete,
    accountId,
    scopeDate: data.date,
  );
  return ReadResult<BridgeTodaySchedule>(
    data: data,
    resolvedRoute: meta.route,
    evidence: evidence,
    partialError: evidence.complete ? null : _incompleteTodayError,
  );
}

Future<ReadResult<BridgeTodaySchedule>> _fetchToday(
  BridgeClient client,
  String accountId,
) async {
  final (data, meta) = bridgeRequireOnlineRead(
    await client.scheduleToday(mode: BridgeReadMode.auto),
  );
  final evidence = DataEvidence(
    origin: DataOrigin.online,
    fetchedAt: DateTime.now(),
    complete: meta.complete,
    savedForOffline: true,
    accountId: accountId,
    scopeDate: data.date,
  );
  return bridgeReadResult<BridgeTodaySchedule>(
    data,
    meta,
    evidence: evidence,
    partialError: evidence.complete ? null : _incompleteTodayError,
  );
}

const _incompleteTodayError = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '课表不完整',
  message: '今日课表只读取到部分数据。',
  retryable: true,
);

Future<List<BridgeCourseHubWeek>> _fetchImportedSchedule(
  BridgeClient client,
  String? scopeKey,
  bool forceRefresh,
) async {
  final term = (scopeKey != null && scopeKey.trim().isNotEmpty)
      ? scopeKey.trim()
      : (await _resolveCurrentTerm(client)).$1;
  if (term == null) return const <BridgeCourseHubWeek>[];
  if (!forceRefresh) {
    final cached = await client.readCourseHubScheduleCached(term: term);
    if (cached.isNotEmpty) return cached;
  }
  final res = await client.scanScheduleImport(term: term);
  return res.weeks;
}

Future<Object?> _fetchCoreScheduleWeek(
  BridgeClient client, {
  String accountId = '',
}) async {
  final (term, termMeta) = await _resolveCurrentTerm(client);
  if (term == null) throw _unresolvedTerm;
  final cachedWeeks = await client.scheduleWeeks(
    term: term,
    mode: BridgeReadMode.cached,
  );
  final List<Week> weeks;
  final BridgeReadMeta? weeksMeta;
  if (cachedWeeks != null && cachedWeeks.$1.isNotEmpty) {
    weeks = cachedWeeks.$1;
    weeksMeta = null;
  } else {
    final loaded = bridgeRequireOnlineRead(
      await client.scheduleWeeks(term: term, mode: BridgeReadMode.auto),
    );
    weeks = loaded.$1;
    weeksMeta = loaded.$2;
  }
  final weekNum = _pickCurrentWeekNumber(weeks) ?? 1;
  final result =
      await fetchLiveDynamicSlot(
            client,
            ScheduleWeekKey(term: term, week: weekNum),
            accountId: accountId,
          )
          as ReadResult<WeeklySchedule>;
  return mergeBridgeReadMeta(mergeBridgeReadMeta(result, termMeta), weeksMeta);
}

String? _selectedTerm(List<Term>? terms) =>
    terms?.where((term) => term.selected).firstOrNull?.itemCode ??
    terms?.firstOrNull?.itemCode;

Future<String?> _currentCachedTermCode(BridgeClient client) async {
  final terms = await client.academicTerms(
    kind: BridgeTermDomain.schedule,
    mode: BridgeReadMode.cached,
  );
  return _selectedTerm(terms?.$1);
}

Future<(String?, BridgeReadMeta?)> _resolveCurrentExamTerm(
  BridgeClient client,
) async {
  final examTerms = await client.academicTerms(
    kind: BridgeTermDomain.exam,
    mode: BridgeReadMode.cached,
  );
  final cachedExam = _selectedTerm(examTerms?.$1);
  if (cachedExam != null) return (cachedExam, null);
  final cachedAcademic = await _currentCachedTermCode(client);
  if (cachedAcademic != null) return (cachedAcademic, null);
  final (terms, meta) = bridgeRequireOnlineRead(
    await client.academicTerms(
      kind: BridgeTermDomain.exam,
      mode: BridgeReadMode.auto,
    ),
  );
  return (_selectedTerm(terms), meta);
}

Future<(String?, BridgeReadMeta?)> _resolveCurrentTerm(
  BridgeClient client,
) async {
  final cached = await _currentCachedTermCode(client);
  if (cached != null) return (cached, null);
  final (terms, meta) = bridgeRequireOnlineRead(
    await client.academicTerms(
      kind: BridgeTermDomain.schedule,
      mode: BridgeReadMode.auto,
    ),
  );
  return (_selectedTerm(terms), meta);
}

int? _pickCurrentWeekNumber(List<Week> weeks) {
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
  final weeks = await client.scheduleWeeks(
    term: term,
    mode: BridgeReadMode.cached,
  );
  final weekNum = _pickCurrentWeekNumber(weeks?.$1 ?? const []);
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
  final terms = await client.academicTerms(
    kind: BridgeTermDomain.exam,
    mode: BridgeReadMode.cached,
  );
  final term = _selectedTerm(terms?.$1) ?? await _currentCachedTermCode(client);
  if (term == null) return null;
  return readLiveLocalDynamicSlot(
    client,
    ExamArrangementKey(term),
    accountId: accountId,
  );
}

const _unresolvedTerm = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '无法确认学期',
  message: '暂时无法确认当前学期，请刷新后重试。',
  retryable: true,
);
