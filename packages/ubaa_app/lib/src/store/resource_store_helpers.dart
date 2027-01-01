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
              (id == CoreSlotId.exams ||
                  id == CoreSlotId.ygdk ||
                  id == CoreSlotId.bykcChosen)) ||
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

bool isScopeDateStale(Object data, DateTime now) {
  final evidence = slotReadEvidence(data);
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
    CoreSlotId.portalIdentity => ResourceSlot<PortalProfile>(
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
    CoreSlotId.importedSchedule => ResourceSlot<List<BridgeCourseHubWeek>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.scheduleToday => ResourceSlot<ReadResult<BridgeTodaySchedule>>(
      staleTime: stale,
      backing: backing,
      isDataStale: isScopeDateStale,
    ),
    CoreSlotId.signinToday => ResourceSlot<ReadResult<List<SigninClass>>>(
      staleTime: stale,
      backing: backing,
      isDataStale: isScopeDateStale,
    ),
    CoreSlotId.evaluation =>
      ResourceSlot<ReadResult<EvaluationCoursesResponse>>(
        staleTime: stale,
        backing: backing,
      ),
    CoreSlotId.ygdk => ResourceSlot<ReadResult<YgdkOverview>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.cgyyOrders => ResourceSlot<ReadResult<CgyyOrdersPage>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.bykcChosen => ResourceSlot<ReadResult<List<BykcChosenCourse>>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.exams => ResourceSlot<ReadResult<ExamArrangement>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.examTerms => ResourceSlot<ReadResult<List<Term>>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.grades => ResourceSlot<ReadResult<GradeData>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.spocAssignments => ResourceSlot<ReadResult<SpocAssignments>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.judgeSummaries =>
      ResourceSlot<ReadResult<List<JudgeAssignmentSummary>>>(
        staleTime: stale,
        backing: backing,
      ),
    CoreSlotId.scheduleWeek => ResourceSlot<ReadResult<WeeklySchedule>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.scheduleWeeks => ResourceSlot<ReadResult<List<Week>>>(
      staleTime: stale,
      backing: backing,
    ),
    CoreSlotId.scheduleTerms => ResourceSlot<ReadResult<List<Term>>>(
      staleTime: stale,
      backing: backing,
    ),
  };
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
  SigninAttendanceCoursesKey() ||
  SigninCourseAttendanceKey() => resource == 'signin',
  ScheduleWeekKey(:final term) || ScheduleWeeksKey(:final term) =>
    resource == 'schedule_import' && (scopeKey == null || scopeKey == term),
  RepairListKey() => resource == 'repair',
  DormitoryKey() => resource == 'dormitory',
  HealthCloudKey() => resource == 'health_cloud',
  IhomeConfigKey() => resource == 'ihome',
  ClassroomsKey() ||
  ClassroomDetailKey() ||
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
  Week? fallbackCurrentWeek,
}) {
  final applicable = filterSlotsForAccountScope(
    kHomeTodoSourceSlots,
    accountScope,
  );
  final spocState = applicable.contains(CoreSlotId.spocAssignments)
      ? (slots[CoreSlotId.spocAssignments]!
                as ResourceSlot<ReadResult<SpocAssignments>>)
            .value
      : null;
  final judgeState = applicable.contains(CoreSlotId.judgeSummaries)
      ? (slots[CoreSlotId.judgeSummaries]!
                as ResourceSlot<ReadResult<List<JudgeAssignmentSummary>>>)
            .value
      : null;
  final ygdkState = applicable.contains(CoreSlotId.ygdk)
      ? (slots[CoreSlotId.ygdk]! as ResourceSlot<ReadResult<YgdkOverview>>)
            .value
      : null;
  final signinState = applicable.contains(CoreSlotId.signinToday)
      ? (slots[CoreSlotId.signinToday]!
                as ResourceSlot<ReadResult<List<SigninClass>>>)
            .value
      : null;
  final cgyyOrdersState = applicable.contains(CoreSlotId.cgyyOrders)
      ? (slots[CoreSlotId.cgyyOrders]!
                as ResourceSlot<ReadResult<CgyyOrdersPage>>)
            .value
      : null;
  final bykcChosenState = applicable.contains(CoreSlotId.bykcChosen)
      ? (slots[CoreSlotId.bykcChosen]!
                as ResourceSlot<ReadResult<List<BykcChosenCourse>>>)
            .value
      : null;
  final examsState = applicable.contains(CoreSlotId.exams)
      ? (slots[CoreSlotId.exams]! as ResourceSlot<ReadResult<ExamArrangement>>)
            .value
      : null;

  Week? currentWeek;
  final weeksRes =
      (slots[CoreSlotId.scheduleWeeks]! as ResourceSlot<ReadResult<List<Week>>>)
          .value
          .data;
  if (weeksRes != null) {
    for (final week in weeksRes.data) {
      if (week.curWeek) {
        currentWeek = week;
        break;
      }
    }
  } else {
    currentWeek = fallbackCurrentWeek;
  }
  return HomeTodoRequest(
    spocAssignments: spocState,
    judgeSummaries: judgeState,
    ygdk: ygdkState,
    signinToday: signinState,
    cgyyOrders: cgyyOrdersState,
    bykcChosen: bykcChosenState,
    exams: examsState,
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
  final scheduleWeeks = stateOf<ReadResult<List<Week>>>(
    CoreSlotId.scheduleWeeks,
  );
  final scheduleTerms = stateOf<ReadResult<List<Term>>>(
    CoreSlotId.scheduleTerms,
  );
  final importedSchedule = stateOf<List<BridgeCourseHubWeek>>(
    CoreSlotId.importedSchedule,
  );
  final spocCourses = stateOf<List<SpocCourse>>(CoreSlotId.spocCourses);
  final spocAssignments = stateOf<ReadResult<SpocAssignments>>(
    CoreSlotId.spocAssignments,
  );
  final judgeSummaries = stateOf<ReadResult<List<JudgeAssignmentSummary>>>(
    CoreSlotId.judgeSummaries,
  );
  final exams = stateOf<ReadResult<ExamArrangement>>(CoreSlotId.exams);
  final examTerms = stateOf<ReadResult<List<Term>>>(CoreSlotId.examTerms);
  final grades = stateOf<ReadResult<GradeData>>(CoreSlotId.grades);
  final weeks = importedSchedule.data ?? const <BridgeCourseHubWeek>[];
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
    identity: stateOf<PortalProfile>(CoreSlotId.portalIdentity).data,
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
      spocAssignments:
          spocAssignments.data?.data.assignments ??
          const <SpocAssignmentSummary>[],
      judgeAssignments:
          judgeSummaries.data?.data ?? const <JudgeAssignmentSummary>[],
      exams: exams.data?.data.all ?? const <Exam>[],
      examTerm:
          exams.data?.evidence?.scopeTerm ??
          _selectedExamTermCode(examTerms.data?.data),
      grades: grades.data?.data.grades ?? const <Grade>[],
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

String? _selectedExamTermCode(List<Term>? terms) {
  if (terms == null) return null;
  for (final term in terms) {
    if (term.selected && term.itemCode.trim().isNotEmpty) {
      return term.itemCode.trim();
    }
  }
  return null;
}

String? resolveCourseHubActiveTermCode({
  ReadResult<List<Week>>? weeksData,
  ReadResult<List<Term>>? termsData,
  ReadResult<SpocAssignments>? spocData,
  ReadResult<GradeData>? gradesData,
  ReadResult<ExamArrangement>? examsData,
}) {
  final weeks = weeksData?.data;
  if (weeks != null) {
    for (final w in weeks) {
      if (w.term.trim().isNotEmpty) return w.term.trim();
    }
  }
  final terms = termsData?.data;
  if (terms != null) {
    for (final t in terms) {
      if (t.selected && t.itemCode.trim().isNotEmpty) {
        return t.itemCode.trim();
      }
    }
    for (final t in terms) {
      if (t.itemCode.trim().isNotEmpty) {
        return t.itemCode.trim();
      }
    }
  }
  if (spocData?.data.termCode case final code? when code.trim().isNotEmpty) {
    return code.trim();
  }
  if (gradesData?.data.termCode case final code? when code.trim().isNotEmpty) {
    return code.trim();
  }
  if (examsData?.evidence?.scopeTerm case final code?
      when code.trim().isNotEmpty) {
    return code.trim();
  }
  return null;
}

String? resolveCourseHubActiveTermName({
  required String? code,
  ReadResult<List<Term>>? termsData,
  ReadResult<SpocAssignments>? spocData,
}) {
  final terms = termsData?.data;
  if (terms != null) {
    for (final t in terms) {
      if ((code != null && t.itemCode.trim() == code) ||
          (code == null && t.selected)) {
        return t.itemName;
      }
    }
  }
  if (spocData?.data.termName case final name? when name.trim().isNotEmpty) {
    return name.trim();
  }
  return null;
}

bool? resolveCourseHubGraduate({
  required AccountScope scope,
  PortalProfile? identity,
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
  final issue = state.issue ?? _slotDataError(state.data);
  if (issue != null) {
    final empty = switch (state.data) {
      null => true,
      ReadResult(data: Iterable items) => items.isEmpty,
      ReadResult(data: SpocAssignments assignments) =>
        assignments.assignments.isEmpty,
      _ => false,
    };
    return CourseHubSourceStatus(
      empty ? CourseHubSourceState.failed : CourseHubSourceState.partial,
      issue,
    );
  }
  return CourseHubSourceStatus(
    state.hasData ? CourseHubSourceState.ready : CourseHubSourceState.notLoaded,
  );
}

DateTime? cachedCoreSlotTimestamp(Object data) => switch (data) {
  UserSummary(:final profileEvidence) => profileEvidence?.fetchedAt,
  PortalProfile(:final fetchedAtTime) ||
  NetworkUsage(:final fetchedAtTime) => fetchedAtTime,
  CampusMetrics() => latestCampusMetricsReading(data),
  _ => slotReadEvidence(data)?.fetchedAt,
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

UiError? _slotDataError(Object? data) => switch (data) {
  ReadMetadata(:final partialError) => partialError,
  _ => null,
};

bool slotHasError(SlotState<dynamic> state) =>
    state.issue != null || _slotDataError(state.data) != null;

bool isCompleteHomeSource(SlotState<dynamic> slot) {
  if (!slot.hasData) return false;
  final data = slot.data;
  final evidence = slotReadEvidence(data);
  return evidence?.complete == true ||
      (_slotDataError(data) == null && evidence == null);
}

HomeTodosReadiness homeReadinessFromSlots(
  Map<CoreSlotId, ResourceSlot<dynamic>> slots,
  AccountScope accountScope,
  SlotState<List<HomeTodo>> todos,
) {
  final sources = filterSlotsForAccountScope(
    kHomeTodoSourceSlots,
    accountScope,
  ).map((id) => slots[id]!.value);
  if (homeAccountScopeResolved(accountScope) &&
      sources.every(isCompleteHomeSource) &&
      todos.hasData) {
    final cached =
        todos.issue != null ||
        sources.any(
          (source) =>
              source.issue != null ||
              _slotDataError(source.data) != null ||
              slotReadEvidence(source.data)?.origin == DataOrigin.persisted,
        );
    return cached ? HomeTodosReadiness.cached : HomeTodosReadiness.settled;
  }
  if (todos.data?.isNotEmpty == true) return HomeTodosReadiness.cached;
  if (todos.issue != null ||
      sources.any(
        (s) =>
            s.issue != null ||
            _slotDataError(s.data) != null ||
            slotReadEvidence(s.data)?.complete == false,
      )) {
    return HomeTodosReadiness.failed;
  }
  return HomeTodosReadiness.waiting;
}

bool shouldRevalidateSlot(
  ResourceSlot<dynamic> slot,
  DateTime now, {
  bool requiredByPage = false,
  bool supersedeInFlight = false,
}) {
  if (!slot.isVisible && !requiredByPage) return false;
  if (supersedeInFlight && slot.value.isBusy) return true;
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
    final state = slots[id]!.value;
    final at = slotReadEvidence(state.data)?.fetchedAt ?? state.updatedAt;
    if (at != null && (latest == null || at.isAfter(latest))) latest = at;
  }
  return latest;
}

bool shouldRetainCompleteSpoc(Object? previous, Object? next) =>
    previous is ReadResult<SpocAssignments> &&
    next is ReadResult<SpocAssignments> &&
    previous.evidence?.complete == true &&
    next.partialError != null &&
    (next.evidence?.complete == true ||
        (next.evidence?.complete == false &&
            previous.data.termCode != next.data.termCode));

void keepCompleteOnUnobservedRead(Object? previous, Object? read) {
  final prevErr = _slotDataError(previous);
  final prevEv = slotReadEvidence(previous);
  final readErr = _slotDataError(read);
  final readEv = slotReadEvidence(read);
  if (previous != null &&
      prevErr == null &&
      prevEv?.complete != false &&
      read != null &&
      readEv?.complete != true &&
      readErr != null) {
    throw readErr;
  }
}

UiError? updateRequiredIssue(ResourceSlot<dynamic> slot) {
  final issue =
      slot.value.issue ??
      switch (slot.value.data) {
        ReadMetadata(:final partialError) => partialError,
        _ => null,
      };
  return issue?.code == UbaaErrorCode.updateRequired ? issue : null;
}
