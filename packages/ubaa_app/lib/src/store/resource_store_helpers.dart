import 'package:ubaa_app/domain.dart';

import '../presentation/course_hub.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';

export '../presentation/course_hub.dart'
    show readCourseHubAssignmentCompletionOverrides;

const List<CoreSlotId> kHomeStartupSlots = <CoreSlotId>[
  CoreSlotId.campusProfile,
  CoreSlotId.scheduleToday,
  CoreSlotId.scheduleTerms,
  CoreSlotId.scheduleWeeks,
  CoreSlotId.scheduleWeek,
  CoreSlotId.exams,
  CoreSlotId.spocAssignments,
  CoreSlotId.judgeSummaries,
  CoreSlotId.evaluation,
  CoreSlotId.ygdk,
  CoreSlotId.bykcChosen,
  CoreSlotId.cgyyOrders,
  CoreSlotId.signinToday,
];

const List<CoreSlotId> kHomeLocalHydrationSlots = <CoreSlotId>[
  CoreSlotId.scheduleTerms,
  CoreSlotId.scheduleWeeks,
  CoreSlotId.importedSchedule,
  CoreSlotId.examTerms,
  CoreSlotId.exams,
  CoreSlotId.spocAssignments,
  CoreSlotId.judgeSummaries,
  CoreSlotId.evaluation,
  CoreSlotId.ygdk,
  CoreSlotId.bykcChosen,
  CoreSlotId.cgyyOrders,
  CoreSlotId.signinToday,
  CoreSlotId.campusMetrics,
  CoreSlotId.networkUsage,
];

const Set<CoreSlotId> kHomeTodoSourceSlots = <CoreSlotId>{
  CoreSlotId.spocAssignments,
  CoreSlotId.judgeSummaries,
  CoreSlotId.ygdk,
  CoreSlotId.signinToday,
  CoreSlotId.cgyyOrders,
  CoreSlotId.bykcChosen,
  CoreSlotId.exams,
  CoreSlotId.scheduleWeeks,
};

List<CoreSlotId> filterSlotsForAccountScope(
  Iterable<CoreSlotId> slots,
  AccountScope scope,
) {
  final isGraduate = scope.academic == StudentKind.graduate;
  final isHangzhou = scope.effectiveCampus == CampusArea.hangzhou;
  return <CoreSlotId>[
    for (final id in slots)
      if (!((isGraduate &&
              (id == CoreSlotId.ygdk || id == CoreSlotId.bykcChosen)) ||
          (isHangzhou && id == CoreSlotId.cgyyOrders)))
        id,
  ];
}

const kCourseHubIndependentSlots = {
  CoreSlotId.spocCourses,
  CoreSlotId.spocAssignments,
  CoreSlotId.judgeSummaries,
};

const kCourseHubAcademicDataSlots = {
  CoreSlotId.importedSchedule,
  CoreSlotId.exams,
  CoreSlotId.grades,
};

final class CourseHubState {
  bool identityLoading = false;
  bool courseHubEntered = false;
  bool visible = false;
  Set<String> judgeOverrides = const <String>{};
  String? judgeOverridesTerm;
  bool judgeLinksAvailable = true;
  List<AgendaEntry> localTodos = const <AgendaEntry>[];
  Map<(String, String), bool> assignmentCompletionOverrides =
      const <(String, String), bool>{};

  Set<CoreSlotId> visibleSources(bool? graduate) => {
    if (visible) ...{
      ...kCourseHubIndependentSlots,
      if (graduate == null) CoreSlotId.portalIdentity,
      if (graduate != true) ...{
        CoreSlotId.scheduleTerms,
        CoreSlotId.scheduleWeeks,
        ...kCourseHubAcademicDataSlots,
      },
    },
  };
}

bool _isScopeDateStale(FeatureResult data, DateTime now) {
  final evidence = data.evidence;
  final scopeDate =
      evidence?.scopeDate ??
      (evidence == null
          ? null
          : homeDateKey(homeCampusTime(evidence.fetchedAt)));
  return scopeDate != null && scopeDate != homeDateKey(homeCampusTime(now));
}

ResourceSlot<dynamic> createCoreResourceSlot(CoreSlotId id) {
  final stale = id.staleTime;
  final backing = id.backing;
  return switch (id) {
    CoreSlotId.homeTodos => ResourceSlot<List<HomeTodo>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.courseHub => ResourceSlot<CourseHubSnapshot>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.campusProfile => ResourceSlot<UserSummary>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.portalIdentity => ResourceSlot<PortalIdentity>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.campusMetrics => ResourceSlot<CampusMetrics>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.networkUsage => ResourceSlot<NetworkUsage>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.spocCourses => ResourceSlot<List<SpocCourse>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.importedSchedule => ResourceSlot<List<CourseHubWeek>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.scheduleToday ||
    CoreSlotId.signinToday => ResourceSlot<FeatureResult>(
      staleTime: stale,
      backing: backing,
      isDataStale: _isScopeDateStale,
    ),
    CoreSlotId.scheduleWeek ||
    CoreSlotId.scheduleWeeks ||
    CoreSlotId.scheduleTerms ||
    CoreSlotId.examTerms ||
    CoreSlotId.spocAssignments ||
    CoreSlotId.judgeSummaries ||
    CoreSlotId.evaluation ||
    CoreSlotId.ygdk ||
    CoreSlotId.bykcChosen ||
    CoreSlotId.cgyyOrders ||
    CoreSlotId.exams ||
    CoreSlotId.grades => ResourceSlot<FeatureResult>(
      staleTime: stale,
      backing: backing,
    ),
  };
}

void applyTypedDynamicSlotData(
  ResourceSlot<dynamic> slot,
  Object data,
  DateTime at, {
  bool stale = true,
  bool allowDuringInFlight = false,
}) {
  if (slot is ResourceSlot<FeatureResult> && data is FeatureResult) {
    slot.seed(
      data,
      updatedAt: data.evidence?.fetchedAt ?? at,
      stale: stale,
      preserveNewer: true,
      allowDuringInFlight: allowDuringInFlight,
    );
  } else if (slot is ResourceSlot<BhpanPage> && data is BhpanPage) {
    slot.seed(
      data,
      updatedAt: at,
      stale: stale,
      preserveNewer: true,
      allowDuringInFlight: allowDuringInFlight,
    );
  } else if (slot is ResourceSlot<List<LibraryLoan>> &&
      data is List<LibraryLoan>) {
    slot.seed(
      data,
      updatedAt: at,
      stale: stale,
      preserveNewer: true,
      allowDuringInFlight: allowDuringInFlight,
    );
  }
}

void applyTypedCoreSlotData(
  CoreSlotId id,
  ResourceSlot<dynamic> slot,
  Object data,
  DateTime at, {
  required bool stale,
  bool allowDuringInFlight = false,
}) {
  switch (id) {
    case CoreSlotId.homeTodos:
      (slot as ResourceSlot<List<HomeTodo>>).seed(
        data as List<HomeTodo>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.courseHub:
      (slot as ResourceSlot<CourseHubSnapshot>).seed(
        data as CourseHubSnapshot,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.campusProfile:
      (slot as ResourceSlot<UserSummary>).seed(
        data as UserSummary,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.portalIdentity:
      (slot as ResourceSlot<PortalIdentity>).seed(
        data as PortalIdentity,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.campusMetrics:
      (slot as ResourceSlot<CampusMetrics>).seed(
        data as CampusMetrics,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.networkUsage:
      (slot as ResourceSlot<NetworkUsage>).seed(
        data as NetworkUsage,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.spocCourses:
      (slot as ResourceSlot<List<SpocCourse>>).seed(
        data as List<SpocCourse>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.importedSchedule:
      (slot as ResourceSlot<List<CourseHubWeek>>).seed(
        data as List<CourseHubWeek>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
    case CoreSlotId.scheduleToday:
    case CoreSlotId.scheduleWeek:
    case CoreSlotId.scheduleWeeks:
    case CoreSlotId.scheduleTerms:
    case CoreSlotId.examTerms:
    case CoreSlotId.spocAssignments:
    case CoreSlotId.judgeSummaries:
    case CoreSlotId.evaluation:
    case CoreSlotId.ygdk:
    case CoreSlotId.bykcChosen:
    case CoreSlotId.cgyyOrders:
    case CoreSlotId.signinToday:
    case CoreSlotId.exams:
    case CoreSlotId.grades:
      (slot as ResourceSlot<FeatureResult>).seed(
        data as FeatureResult,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
        allowDuringInFlight: allowDuringInFlight,
      );
  }
}

List<CoreSlotId> coreSlotsForResource(String resource) => switch (resource) {
  'spoc' => const [CoreSlotId.spocAssignments, CoreSlotId.homeTodos],
  'judge' => const [CoreSlotId.judgeSummaries, CoreSlotId.homeTodos],
  'evaluation' => const [CoreSlotId.evaluation],
  'schedule_import' => const [
    CoreSlotId.importedSchedule,
    CoreSlotId.scheduleTerms,
    CoreSlotId.scheduleWeeks,
    CoreSlotId.scheduleWeek,
    CoreSlotId.scheduleToday,
  ],
  'ygdk' => const [CoreSlotId.ygdk, CoreSlotId.homeTodos],
  'bykc' => const [CoreSlotId.bykcChosen, CoreSlotId.homeTodos],
  'cgyy' => const [CoreSlotId.cgyyOrders, CoreSlotId.homeTodos],
  'hangzhou_cgyy' => const <CoreSlotId>[],
  'signin' => const [CoreSlotId.signinToday, CoreSlotId.homeTodos],
  'campus' => const [
    CoreSlotId.portalIdentity,
    CoreSlotId.campusMetrics,
    CoreSlotId.networkUsage,
  ],
  _ => const <CoreSlotId>[],
};

bool matchesDynamicResource(
  DynamicResourceKey key,
  String resource, {
  String? scopeKey,
}) => switch (key) {
  CgyyKey(:final hangzhou) => resource == (hangzhou ? 'hangzhou_cgyy' : 'cgyy'),
  LibbookKey() => resource == 'libbook',
  BykcKey() => resource == 'bykc',
  LibraryLoansKey() => resource == 'library_loans',
  SpocDetailKey() => resource == 'spoc',
  JudgeSummariesKey() || JudgeDetailKey() => resource == 'judge',
  YgdkRecordsKey() => resource == 'ygdk',
  ScheduleWeekKey(:final term) || ScheduleWeeksKey(:final term) =>
    resource == 'schedule_import' && (scopeKey == null || scopeKey == term),
  ClassroomsKey() ||
  ExamArrangementKey() ||
  GradesTermKey() ||
  GradesOverviewKey() => false,
};

bool shouldOnlineRefreshDynamicOnEvent(
  DynamicResourceKey key,
  String resource,
) => matchesDynamicResource(key, resource) && key.autoRefreshOnEvent;

HomeTodoRequest buildHomeTodoRequestFromSlots(
  Map<CoreSlotId, ResourceSlot<dynamic>> slots, {
  required DateTime now,
  required String? accountId,
  required YgdkReminderSettings reminder,
  required AccountScope accountScope,
}) {
  SlotState<FeatureResult> stateOf(CoreSlotId id) =>
      (slots[id]! as ResourceSlot<FeatureResult>).value;
  final applicable = filterSlotsForAccountScope(
    kHomeTodoSourceSlots,
    accountScope,
  );
  final snapshots = <FeatureId, FeatureSnapshot>{};
  void put(FeatureId f, CoreSlotId id) {
    if (!applicable.contains(id)) return;
    final state = stateOf(id);
    final res = state.data;
    if (res == null) return;
    snapshots[f] = FeatureSnapshot(
      feature: f,
      status: state.stale
          ? FeatureLoadStatus.stale
          : (res.isEmpty ? FeatureLoadStatus.empty : FeatureLoadStatus.success),
      summary: res.summary,
      overview: res.overview,
      details: res.details,
      resolvedRoute: res.resolvedRoute,
      updatedAt: state.updatedAt ?? res.evidence?.fetchedAt,
      evidence: res.evidence,
      readContext: FeatureReadContext(requestRevision: 0),
    );
  }

  put(FeatureId.spoc, CoreSlotId.spocAssignments);
  put(FeatureId.judge, CoreSlotId.judgeSummaries);
  put(FeatureId.ygdk, CoreSlotId.ygdk);
  put(FeatureId.signin, CoreSlotId.signinToday);
  put(FeatureId.bykc, CoreSlotId.bykcChosen);
  put(FeatureId.cgyy, CoreSlotId.cgyyOrders);
  put(FeatureId.exam, CoreSlotId.exams);

  WeekPresentation? currentWeek;
  final weeksRes = stateOf(CoreSlotId.scheduleWeeks).data;
  if (weeksRes != null) {
    for (final d in weeksRes.details) {
      final p = d.presentation;
      if (p is WeekPresentation && p.current) {
        currentWeek = p;
        break;
      }
    }
  }
  return HomeTodoRequest(
    snapshots: snapshots,
    now: now,
    accountId: accountId,
    currentWeek: currentWeek,
    currentWeekRoute: weeksRes?.resolvedRoute,
    reminder: reminder,
  );
}

CourseHubSnapshot? buildCourseHubSnapshotFromSlots(
  Map<CoreSlotId, ResourceSlot<dynamic>> slots, {
  required AccountScope accountScope,
  required CourseHubState state,
  required DateTime now,
}) {
  SlotState<T> stateOf<T>(CoreSlotId id) =>
      (slots[id]! as ResourceSlot<T>).value;
  final scheduleWeeks = stateOf<FeatureResult>(CoreSlotId.scheduleWeeks);
  final scheduleTerms = stateOf<FeatureResult>(CoreSlotId.scheduleTerms);
  final importedSchedule = stateOf<List<CourseHubWeek>>(
    CoreSlotId.importedSchedule,
  );
  final spocCourses = stateOf<List<SpocCourse>>(CoreSlotId.spocCourses);
  final spocAssignments = stateOf<FeatureResult>(CoreSlotId.spocAssignments);
  final judgeSummaries = stateOf<FeatureResult>(CoreSlotId.judgeSummaries);
  final exams = stateOf<FeatureResult>(CoreSlotId.exams);
  final grades = stateOf<FeatureResult>(CoreSlotId.grades);
  final gradeTerm = grades.data?.overview;
  final weeks = importedSchedule.data ?? const <CourseHubWeek>[];
  if (!state.courseHubEntered &&
      !stateOf<CourseHubSnapshot>(CoreSlotId.courseHub).hasData &&
      weeks.isEmpty &&
      spocCourses.data == null &&
      spocAssignments.data == null &&
      judgeSummaries.data == null &&
      exams.data == null &&
      grades.data == null) {
    return null;
  }
  final grad = resolveCourseHubGraduate(
    scope: accountScope,
    identity: stateOf<PortalIdentity>(CoreSlotId.portalIdentity).data,
    profile: stateOf<UserSummary>(CoreSlotId.campusProfile).data,
  );
  final term = resolveCourseHubActiveTermCode(
    weeksData: scheduleWeeks.data,
    termsData: scheduleTerms.data,
    spocData: spocAssignments.data,
    gradesData: grades.data,
    examsData: exams.data,
  );
  final termName = resolveCourseHubActiveTermName(
    code: term,
    termsData: scheduleTerms.data,
    spocData: spocAssignments.data,
  );
  final notGrad = grad == true;
  final pendingGrad = grad == null && state.identityLoading;
  return buildCourseHub(
    termCode: term,
    termName: termName,
    graduate: grad,
    now: now,
    schedule: CourseHubScheduleData(
      weeks: weeks,
      overrides: state.judgeOverridesTerm == term
          ? state.judgeOverrides
          : const <String>{},
      judgeLinksAvailable: state.judgeLinksAvailable,
    ),
    data: CourseHubSourceData(
      spocCourses: spocCourses.data ?? const <SpocCourse>[],
      spocAssignments: spocAssignments.data?.details ?? const <FeatureDetail>[],
      judgeAssignments: judgeSummaries.data?.details ?? const <FeatureDetail>[],
      exams: exams.data?.details ?? const <FeatureDetail>[],
      grades: gradeTerm is GradesTermOverview ? gradeTerm.grades : const [],
      statuses: <CourseHubSource, CourseHubSourceStatus>{
        CourseHubSource.schedule: courseHubSlotStatus(
          importedSchedule,
          notApplicable: notGrad,
          forceLoading: pendingGrad,
        ),
        CourseHubSource.spocCourses: courseHubSlotStatus(spocCourses),
        CourseHubSource.spocAssignments: courseHubSlotStatus(spocAssignments),
        CourseHubSource.judgeAssignments: courseHubSlotStatus(judgeSummaries),
        CourseHubSource.exams: courseHubSlotStatus(
          exams,
          notApplicable: notGrad,
          forceLoading: pendingGrad,
        ),
        CourseHubSource.grades: courseHubSlotStatus(
          grades,
          notApplicable: notGrad,
          forceLoading: pendingGrad,
        ),
      },
      localTodos: state.localTodos,
      assignmentCompletionOverrides: state.assignmentCompletionOverrides,
    ),
  );
}

String? resolveCourseHubActiveTermCode({
  FeatureResult? weeksData,
  FeatureResult? termsData,
  FeatureResult? spocData,
  FeatureResult? gradesData,
  FeatureResult? examsData,
}) {
  final weeks = weeksData?.details;
  if (weeks != null) {
    for (final d in weeks) {
      final p = d.presentation;
      if (p is WeekPresentation) {
        if (p.responseTerm.trim().isNotEmpty) return p.responseTerm.trim();
        if (p.requestTerm.trim().isNotEmpty) return p.requestTerm.trim();
      }
    }
  }
  final terms = termsData?.details;
  if (terms != null) {
    for (final d in terms) {
      final p = d.presentation;
      if (p is TermPresentation && p.selected && p.code.trim().isNotEmpty) {
        return p.code.trim();
      }
    }
    for (final d in terms) {
      final p = d.presentation;
      if (p is TermPresentation && p.code.trim().isNotEmpty) {
        return p.code.trim();
      }
    }
  }
  if (spocData?.overview case final SpocTermOverview o
      when o.termCode.trim().isNotEmpty) {
    return o.termCode.trim();
  }
  if (gradesData?.overview case final GradesTermOverview g
      when g.termCode.trim().isNotEmpty) {
    return g.termCode.trim();
  }
  final examDetails = examsData?.details;
  if (examDetails != null) {
    for (final d in examDetails) {
      final p = d.presentation;
      if (p is ExamPresentation && p.requestTerm?.trim().isNotEmpty == true) {
        return p.requestTerm!.trim();
      }
    }
  }
  return null;
}

String? resolveCourseHubActiveTermName({
  required String? code,
  FeatureResult? termsData,
  FeatureResult? spocData,
}) {
  final terms = termsData?.details;
  if (terms != null) {
    for (final d in terms) {
      final p = d.presentation;
      if (p is TermPresentation &&
          ((code != null && p.code.trim() == code) ||
              (code == null && p.selected))) {
        return d.title;
      }
    }
  }
  if (spocData?.overview case final SpocTermOverview o
      when o.termName?.trim().isNotEmpty == true) {
    return o.termName!.trim();
  }
  return null;
}

bool? resolveCourseHubGraduate({
  required AccountScope scope,
  PortalIdentity? identity,
  UserSummary? profile,
}) {
  switch (scope.academic) {
    case StudentKind.graduate:
      return true;
    case StudentKind.undergraduate:
      return false;
    case null:
      break;
  }
  final raw = identity?.identity ?? profile?.idCardTypeName;
  if (raw == null) return null;
  if (raw.contains('研究生') || raw.contains('硕士') || raw.contains('博士')) {
    return true;
  }
  if (raw.contains('本科')) return false;
  return null;
}

CourseHubSourceStatus courseHubSlotStatus(
  SlotState<dynamic> state, {
  bool notApplicable = false,
  bool forceLoading = false,
}) {
  if (notApplicable) {
    return const CourseHubSourceStatus(CourseHubSourceState.notApplicable);
  }
  if (forceLoading || (state.isBusy && !state.hasData)) {
    return const CourseHubSourceStatus(CourseHubSourceState.loading);
  }
  final data = state.data;
  if (state.issue != null && !state.hasData) {
    return CourseHubSourceStatus(CourseHubSourceState.failed, state.issue);
  }
  if (data is FeatureResult &&
      data.error != null &&
      data.details.isEmpty &&
      data.overview == null) {
    return CourseHubSourceStatus(CourseHubSourceState.failed, data.error);
  }
  if (state.hasData) {
    return state.issue == null
        ? const CourseHubSourceStatus(CourseHubSourceState.ready)
        : CourseHubSourceStatus(CourseHubSourceState.partial, state.issue);
  }
  return const CourseHubSourceStatus(CourseHubSourceState.notLoaded);
}

DateTime? cachedCoreSlotTimestamp(Object data) => switch (data) {
  FeatureResult(:final evidence) => evidence?.fetchedAt,
  UserSummary(:final profileEvidence) => profileEvidence?.fetchedAt,
  PortalIdentity(:final fetchedAt) ||
  NetworkUsage(:final fetchedAt) => fetchedAt,
  CampusMetrics() => latestCampusMetricsReading(data),
  _ => null,
};

DateTime? latestCampusMetricsReading(CampusMetrics metrics) {
  DateTime? latest;
  for (final metric in [
    metrics.networkBalance,
    metrics.cardBalance,
    metrics.unreadMail,
    metrics.borrowedBooks,
    metrics.cloudStorageRemaining,
  ]) {
    final at = metric?.fetchedAt;
    if (at != null && (latest == null || at.isAfter(latest))) latest = at;
  }
  return latest;
}

enum HomeTodosReadiness { waiting, settled, cached, failed }

bool homeAccountScopeResolved(AccountScope scope) =>
    scope.academic != null &&
    (scope.campusPreference != CampusPreference.auto ||
        scope.detectedCampus != null);

bool isCompleteHomeSource(SlotState<FeatureResult> slot) =>
    slot.hasData &&
    (slot.data?.evidence?.complete == true ||
        (slot.data?.error == null && slot.data?.evidence == null));

HomeTodosReadiness homeReadinessFromSlots(
  Map<CoreSlotId, ResourceSlot<dynamic>> slots,
  AccountScope accountScope,
  SlotState<List<HomeTodo>> todos,
) {
  final sources = filterSlotsForAccountScope(
    kHomeTodoSourceSlots,
    accountScope,
  ).map((id) => (slots[id]! as ResourceSlot<FeatureResult>).value);
  if (homeAccountScopeResolved(accountScope) &&
      sources.every(isCompleteHomeSource) &&
      todos.hasData) {
    final cached =
        todos.issue != null ||
        sources.any(
          (source) =>
              source.issue != null ||
              source.data?.error != null ||
              source.data?.evidence?.origin == DataOrigin.persisted,
        );
    return cached ? HomeTodosReadiness.cached : HomeTodosReadiness.settled;
  }
  if (todos.data?.isNotEmpty == true) return HomeTodosReadiness.cached;
  if (todos.issue != null ||
      sources.any(
        (s) =>
            s.issue != null ||
            s.data?.error != null ||
            s.data?.evidence?.complete == false,
      )) {
    return HomeTodosReadiness.failed;
  }
  return HomeTodosReadiness.waiting;
}

bool shouldRevalidateSlot(
  ResourceSlot<dynamic> slot,
  DateTime now, {
  bool requiredByPage = false,
}) {
  if (!slot.isVisible && !requiredByPage) return false;
  final s = slot.value;
  final initialized =
      s.hasData || s.stale || s.updatedAt != null || s.issue != null;
  return initialized && slot.isStale(now);
}

const homeOverlayIssue = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '无法读取日程状态',
  message: '暂时无法核对待办的隐藏和完成状态，请重试。',
  retryable: true,
);

UiError agendaOverlayIssue(AgendaFailure failure) => switch (failure) {
  AgendaFailure.busy => const UiError(
    code: UbaaErrorCode.timeout,
    kind: UbaaErrorKind.internal,
    title: '日程存储繁忙',
    message: '本机日程正在读写，请稍后重试。',
    retryable: true,
  ),
  AgendaFailure.corrupt => const UiError(
    code: UbaaErrorCode.internalError,
    kind: UbaaErrorKind.internal,
    title: '日程数据损坏',
    message: '本机日程文件无法读取，请联系反馈或清空日程后重试。',
    retryable: false,
  ),
  AgendaFailure.unsupportedVersion => const UiError(
    code: UbaaErrorCode.updateRequired,
    kind: UbaaErrorKind.internal,
    title: '需要更新应用',
    message: '当前版本无法读取较新的日程数据，请更新应用后再试。',
    retryable: false,
  ),
  AgendaFailure.capacity => const UiError(
    code: UbaaErrorCode.internalError,
    kind: UbaaErrorKind.internal,
    title: '日程存储空间不足',
    message: '本机日程已达到容量上限，请清理部分旧事项后重试。',
    retryable: false,
  ),
  AgendaFailure.superseded => const UiError(
    code: UbaaErrorCode.operationConflict,
    kind: UbaaErrorKind.internal,
    title: '日程状态已切换',
    message: '账号或日程句柄已变更，请刷新后重试。',
    retryable: true,
  ),
  AgendaFailure.invalidInput => const UiError(
    code: UbaaErrorCode.invalidInput,
    kind: UbaaErrorKind.input,
    title: '日程请求无效',
    message: '无法处理当前的日程状态请求，请重试。',
    retryable: false,
  ),
  AgendaFailure.inactive || AgendaFailure.unavailable => homeOverlayIssue,
};

DateTime? homeObservationTime(
  Map<CoreSlotId, ResourceSlot<dynamic>> slots,
  AccountScope scope,
) {
  DateTime? latest;
  for (final id in filterSlotsForAccountScope(kHomeTodoSourceSlots, scope)) {
    final state = (slots[id]! as ResourceSlot<FeatureResult>).value;
    final at = state.data?.evidence?.fetchedAt ?? state.updatedAt;
    if (at != null && (latest == null || at.isAfter(latest))) latest = at;
  }
  return latest;
}

bool shouldRetainCompleteSpoc(Object? previous, Object? next) =>
    previous is FeatureResult &&
    next is FeatureResult &&
    previous.evidence?.complete == true &&
    next.error != null &&
    (next.evidence?.complete == true ||
        (next.evidence?.complete == false &&
            previous.overview is SpocTermOverview &&
            next.overview is SpocTermOverview &&
            (previous.overview! as SpocTermOverview).termCode !=
                (next.overview! as SpocTermOverview).termCode));

void keepCompleteOnUnobservedRead(Object? previous, Object? read) {
  if (previous is FeatureResult &&
      previous.error == null &&
      previous.evidence?.complete != false &&
      read is FeatureResult &&
      read.evidence?.complete != true &&
      read.error != null) {
    throw read.error!;
  }
}

UiError? updateRequiredIssue(ResourceSlot<dynamic> slot) {
  final data = slot.value.data;
  final issue = slot.value.issue ?? (data is FeatureResult ? data.error : null);
  return issue?.code == UbaaErrorCode.updateRequired ? issue : null;
}
