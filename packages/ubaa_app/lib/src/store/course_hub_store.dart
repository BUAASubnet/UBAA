import 'dart:async';

import 'package:ubaa_domain/ubaa_domain.dart';

import 'package:ubaa_platform/ubaa_platform.dart' show DiagnosticOperation;
import '../controller/diagnostic_calls.dart';
import '../bridge/bridge_adapter.dart';
import 'resource_keys.dart';
import 'resource_store.dart';
import 'resource_store_helpers.dart';

/// 课程汇总（CourseHub）在 [ResourceStore] 上的身份识别、按需加载与状态投影扩展。
extension CourseHubResourceStore on ResourceStore {
  String? get activeTermCode => resolveCourseHubActiveTermCode(
    weeksData: scheduleWeeks.value.data,
    termsData: scheduleTerms.value.data,
    spocData: spocAssignments.value.data,
    gradesData: grades.value.data,
    examsData: exams.value.data,
  );

  String? get activeTermName => resolveCourseHubActiveTermName(
    code: activeTermCode,
    termsData: scheduleTerms.value.data,
    spocData: spocAssignments.value.data,
  );

  void setCourseHubVisible(bool visible) => courseHubState.visible = visible;

  Future<void> refreshCourseHubLocalTodos(AgendaService? agendaService) async {
    if (isDisposed || agendaService == null) {
      courseHubState.localTodos = const <AgendaEntry>[];
      courseHubState.assignmentCompletionOverrides =
          const <(String, String), bool>{};
      rebuildCourseHubSnapshot();
      return;
    }
    final epoch = sessionGeneration;
    final nowCampus = campusDate(currentTimestamp());
    try {
      final (result, overrides) = await (
        agendaService.queryLocal(
          AgendaQuery(
            route: ConnectionMode.direct,
            term: activeTermCode ?? '',
            from: agendaDate(nowCampus.subtract(const Duration(days: 365))),
            to: agendaDate(nowCampus.add(const Duration(days: 365))),
            now: agendaTime(nowCampus),
            includeHidden: false,
            ygdkEnabled: false,
            ygdkWeekDone: false,
            ygdkTermDone: false,
          ),
        ),
        readCourseHubAssignmentCompletionOverrides(
          agendaService: agendaService,
          spocData: spocAssignments.value.data,
          judgeData: judgeSummaries.value.data,
          isCurrent: () => !isDisposed && epoch == sessionGeneration,
        ),
      ).wait;
      if (isDisposed || epoch != sessionGeneration) return;
      courseHubState.localTodos = List<AgendaEntry>.unmodifiable(
        result.entries.where((entry) {
          final local = entry.local;
          return local != null &&
              local.content.kind == AgendaKind.task &&
              !entry.hidden &&
              local.content.courseKey?.trim().isNotEmpty == true;
        }),
      );
      if (overrides != null) {
        courseHubState.assignmentCompletionOverrides = overrides;
      }
      rebuildCourseHubSnapshot();
    } on Object catch (error, stack) {
      if (isDisposed || epoch != sessionGeneration) return;
      diagnostics.capture(
        DiagnosticOperation.courseHub,
        error,
        stack,
        background: true,
      );
      // 日程服务尚未打开或暂时不可用时保留现有本地待办。
    }
  }

  Future<void> ensureCourseHubLoaded({
    AgendaService? agendaService,
    bool forceRefresh = false,
  }) async {
    final client = activeBridgeClient;
    if (isDisposed || client == null) return;
    final epoch = sessionGeneration;
    courseHubState.courseHubEntered = true;
    await _hydrateCourseHubLocal(client, epoch);
    if (isDisposed || epoch != sessionGeneration) return;
    rebuildCourseHubSnapshot();

    final independentTasks = <Future<void>>[
      for (final id in kCourseHubIndependentSlots)
        _ensureCourseHubSlot(id, forceRefresh: forceRefresh),
      if (agendaService != null) refreshCourseHubLocalTodos(agendaService),
    ];

    await _resolveCourseHubIdentity(client, epoch);
    if (isDisposed || epoch != sessionGeneration) return;
    rebuildCourseHubSnapshot();

    final isGrad = effectiveGraduate == true;
    final academicTasks = <Future<void>>[];
    if (!isGrad) {
      await _ensureCourseHubSlot(
        CoreSlotId.scheduleTerms,
        forceRefresh: forceRefresh,
      );
      if (isDisposed || epoch != sessionGeneration) return;
      final selectedTerms = scheduleTerms.value.data?.details
          .map((d) => d.presentation)
          .whereType<TermPresentation>()
          .where((t) => t.selected)
          .toList(growable: false);
      final hasUniqueTerm = selectedTerms != null && selectedTerms.length == 1;
      if (hasUniqueTerm) {
        academicTasks.add(
          _ensureCourseHubSlot(
            CoreSlotId.scheduleWeeks,
            forceRefresh: forceRefresh,
          ),
        );
      }
      academicTasks.addAll([
        for (final id in kCourseHubAcademicDataSlots)
          _ensureCourseHubSlot(id, forceRefresh: forceRefresh),
      ]);
    }
    rebuildCourseHubSnapshot();
    await Future.wait<void>([...independentTasks, ...academicTasks]);
    if (isDisposed || epoch != sessionGeneration) return;
    if (agendaService != null) {
      await refreshCourseHubAssignmentOverrides(agendaService);
      if (isDisposed || epoch != sessionGeneration) return;
    }
    await _loadCourseHubJudgeOverrides(client, epoch);
    if (isDisposed || epoch != sessionGeneration) return;
    rebuildCourseHubSnapshot();
  }

  Future<void> _hydrateCourseHubLocal(
    BridgeSessionClient client,
    int epoch,
  ) async {
    const slots = <CoreSlotId>[
      CoreSlotId.scheduleTerms,
      CoreSlotId.scheduleWeeks,
      CoreSlotId.importedSchedule,
      CoreSlotId.spocAssignments,
      CoreSlotId.judgeSummaries,
      CoreSlotId.exams,
      CoreSlotId.grades,
      CoreSlotId.portalIdentity,
      CoreSlotId.campusProfile,
    ];
    await Future.wait<void>([
      for (final id in slots)
        if (!coreSlot(id).value.hasData) reloadLocalCoreSlot(client, id, epoch),
    ]);
  }

  Future<void> _resolveCourseHubIdentity(
    BridgeSessionClient client,
    int epoch,
  ) async {
    if (effectiveGraduate != null) return;
    courseHubState.identityLoading = true;
    rebuildCourseHubSnapshot();
    try {
      final scope = await client.accountScope();
      if (isDisposed || epoch != sessionGeneration) return;
      accountScopeSnapshot = scope;
      if (effectiveGraduate != null) return;
      final cached = await client.readCachedCampusAccount();
      if (isDisposed || epoch != sessionGeneration) return;
      if (cached.identity case final identity?) {
        portalIdentity.seed(
          identity,
          updatedAt: identity.fetchedAt,
          stale: false,
        );
      }
      if (effectiveGraduate != null) return;
      await refreshCoreSlot(
        CoreSlotId.portalIdentity,
        userInitiated: false,
        forceRefresh: false,
      );
    } on Object catch (error, stack) {
      if (isDisposed || epoch != sessionGeneration) return;
      diagnostics.capture(
        DiagnosticOperation.courseHub,
        error,
        stack,
        background: true,
      );
      // 身份解析失败时安全降级，不阻塞其余学习数据加载。
    } finally {
      courseHubState.identityLoading = false;
    }
  }

  Future<void> _ensureCourseHubSlot(
    CoreSlotId id, {
    required bool forceRefresh,
  }) {
    final slot = coreSlot(id);
    final state = slot.value;
    if (!forceRefresh &&
        state.hasData &&
        !state.stale &&
        !slot.isStale(currentTimestamp())) {
      return Future<void>.value();
    }
    return refreshCoreSlot(
      id,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _loadCourseHubJudgeOverrides(
    BridgeSessionClient client,
    int epoch,
  ) async {
    final term = activeTermCode;
    if (effectiveGraduate != false || term == null || term.isEmpty) {
      courseHubState.judgeOverridesTerm = null;
      courseHubState.judgeOverrides = const <String>{};
      return;
    }
    try {
      final overrides = await client.readJudgeOverrides(term: term);
      if (isDisposed || epoch != sessionGeneration) return;
      courseHubState.judgeOverridesTerm = term;
      courseHubState.judgeOverrides = overrides.toSet();
      courseHubState.judgeLinksAvailable = true;
    } on Object catch (error, stack) {
      if (isDisposed || epoch != sessionGeneration) return;
      diagnostics.capture(
        DiagnosticOperation.courseHub,
        error,
        stack,
        background: true,
      );
      courseHubState.judgeLinksAvailable = false;
    }
  }

  Future<void> setCourseHubJudgeLink(
    String courseKey,
    String judgeCourseId,
    bool linked,
  ) async {
    final client = activeBridgeClient;
    if (isDisposed || client == null) return;
    final term = activeTermCode;
    if (term == null || term.isEmpty) return;
    await client.setCourseHubLink(
      term: term,
      courseId: judgeCourseId,
      linked: linked,
    );
    if (isDisposed) return;
    final next = Set<String>.from(
      courseHubState.judgeOverridesTerm == term
          ? courseHubState.judgeOverrides
          : const <String>{},
    );
    if (linked) {
      next.remove(judgeCourseId);
    } else {
      next.add(judgeCourseId);
    }
    courseHubState.judgeOverridesTerm = term;
    courseHubState.judgeOverrides = Set<String>.unmodifiable(next);
    courseHubState.judgeLinksAvailable = true;
    rebuildCourseHubSnapshot();
  }
}
