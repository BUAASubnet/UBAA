import 'package:ubaa_domain/ubaa_domain.dart';

import 'resource_keys.dart';
import 'resource_slot.dart';

final class CourseHubState {
  bool identityLoading = false;
  bool courseHubEntered = false;
  Set<String> judgeOverrides = const <String>{};
  String? judgeOverridesTerm;
  bool judgeLinksAvailable = true;
  List<AgendaEntry> localTodos = const <AgendaEntry>[];

  void reset() {
    identityLoading = false;
    courseHubEntered = false;
    judgeOverrides = const <String>{};
    judgeOverridesTerm = null;
    judgeLinksAvailable = true;
    localTodos = const <AgendaEntry>[];
  }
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
    CoreSlotId.signinToday ||
    CoreSlotId.exams ||
    CoreSlotId.grades => ResourceSlot<FeatureResult>(
      staleTime: stale,
      backing: backing,
    ),
  };
}

void applyTypedCoreSlotData(
  CoreSlotId id,
  ResourceSlot<dynamic> slot,
  Object data,
  DateTime at, {
  required bool stale,
}) {
  switch (id) {
    case CoreSlotId.homeTodos:
      (slot as ResourceSlot<List<HomeTodo>>).seed(
        data as List<HomeTodo>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.courseHub:
      (slot as ResourceSlot<CourseHubSnapshot>).seed(
        data as CourseHubSnapshot,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.campusProfile:
      (slot as ResourceSlot<UserSummary>).seed(
        data as UserSummary,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.portalIdentity:
      (slot as ResourceSlot<PortalIdentity>).seed(
        data as PortalIdentity,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.campusMetrics:
      (slot as ResourceSlot<CampusMetrics>).seed(
        data as CampusMetrics,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.networkUsage:
      (slot as ResourceSlot<NetworkUsage>).seed(
        data as NetworkUsage,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.spocCourses:
      (slot as ResourceSlot<List<SpocCourse>>).seed(
        data as List<SpocCourse>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
      );
    case CoreSlotId.importedSchedule:
      (slot as ResourceSlot<List<CourseHubWeek>>).seed(
        data as List<CourseHubWeek>,
        updatedAt: at,
        stale: stale,
        preserveNewer: true,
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
      );
  }
}

List<CoreSlotId> coreSlotsForResource(String resource) => switch (resource) {
  'spoc' => const [CoreSlotId.spocAssignments, CoreSlotId.homeTodos],
  'judge' => const [CoreSlotId.judgeSummaries, CoreSlotId.homeTodos],
  'evaluation' => const [CoreSlotId.evaluation, CoreSlotId.homeTodos],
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

bool matchesDynamicResource(DynamicResourceKey key, String resource) =>
    switch (key) {
      CgyySitesKey(:final hangzhou) ||
      CgyyDayKey(:final hangzhou) ||
      CgyyOrdersKey(
        :final hangzhou,
      ) => hangzhou ? resource == 'hangzhou_cgyy' : resource == 'cgyy',
      CgyyOrderDetailKey() => resource == 'cgyy',
      LibbookLibrariesKey() ||
      LibbookAreasKey() ||
      LibbookAreaDetailKey() ||
      LibbookSeatsKey() ||
      LibbookBookingsKey() => resource == 'libbook',
      BhpanDirKey() => resource == 'bhpan',
      BykcCoursesKey() ||
      BykcCourseDetailKey() ||
      BykcStatisticsKey() ||
      BykcProfileKey() ||
      BykcChosenDetailKey() => resource == 'bykc',
      LibraryLoansKey() => resource == 'library_loans',
      CloudPrintKey() => resource == 'cloud_print',
      SpocDetailKey() => resource == 'spoc',
      JudgeSummariesKey() || JudgeDetailKey() => resource == 'judge',
      YgdkRecordsKey() => resource == 'ygdk',
      ScheduleWeekKey() || ScheduleWeeksKey() => resource == 'schedule_import',
      ClassroomsKey() ||
      ExamArrangementKey() ||
      GradesTermKey() ||
      GradesOverviewKey() => false,
    };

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
