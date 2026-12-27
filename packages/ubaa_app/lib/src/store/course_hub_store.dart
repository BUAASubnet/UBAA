import 'dart:async';

import 'package:ubaa_app/domain.dart';

import 'package:ubaa_app/platform.dart' show DiagnosticOperation;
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

  bool _ready(CoreSlotId id) {
    final slot = coreSlot(id);
    final state = slot.value;
    final data = state.data;
    return state.hasData &&
        !state.isBusy &&
        state.issue == null &&
        !slot.isStale(currentTimestamp()) &&
        !(data is ReadMetadata &&
            (data.partialError != null || data.evidence?.complete == false));
  }

  String? get _selectedTerm => scheduleTerms.value.data?.data
      .where((t) => t.selected)
      .singleOrNull
      ?.itemCode
      .trim();

  // 课表导入会分批更新资源槽。只有覆盖当前学期全部教学周，才能据此判断课程是否重名。
  bool _coversTerm(String term) {
    final weeks = scheduleWeeks.value.data?.data;
    final loaded = importedSchedule.value.data;
    if (weeks == null ||
        weeks.isEmpty ||
        loaded == null ||
        weeks.length != loaded.length) {
      return false;
    }
    final ranges = {for (final w in loaded) (w.week.startDate, w.week.endDate)};
    return weeks.every(
      (w) => w.term.trim() == term && ranges.remove((w.startDate, w.endDate)),
    );
  }

  String? get courseCatalogTerm {
    if (!_ready(CoreSlotId.spocCourses)) return null;
    if (effectiveGraduate == true) {
      final termCode = spocAssignments.value.data?.data.termCode.trim();
      return _ready(CoreSlotId.spocAssignments) &&
              termCode != null &&
              termCode.isNotEmpty
          ? termCode
          : null;
    }
    final term = _selectedTerm;
    if (effectiveGraduate != false ||
        term == null ||
        term.isEmpty ||
        !_ready(CoreSlotId.scheduleTerms) ||
        !_ready(CoreSlotId.scheduleWeeks) ||
        !_ready(CoreSlotId.importedSchedule) ||
        !_coversTerm(term)) {
      return null;
    }
    return term;
  }

  /// 仅补齐定位课程所需的数据，不启动整个学习页的成绩、考试和希冀查询。
  Future<void> ensureCourseCatalog(Future<bool> Function() valid) async {
    final client = activeBridgeClient;
    if (isDisposed || client == null) return;
    if (courseCatalogTerm != null) {
      rebuildCourseHubSnapshot();
      return;
    }
    final epoch = sessionGeneration;
    Future<bool> current() async =>
        await valid() && !isDisposed && epoch == sessionGeneration;
    if (effectiveGraduate == null) {
      await _resolveCourseHubIdentity(client, epoch);
    }
    if (!await current() || effectiveGraduate == null) return;
    Future<bool> load(CoreSlotId id) async {
      if (_ready(id)) return true;
      await _ensureCourseHubSlot(id, forceRefresh: coreSlot(id).value.hasData);
      return await current() && _ready(id);
    }

    if (effectiveGraduate == true) {
      if (!await load(CoreSlotId.spocAssignments)) return;
    } else {
      if (!await load(CoreSlotId.scheduleTerms)) return;
      final term = _selectedTerm;
      if (term == null ||
          term.isEmpty ||
          !await load(CoreSlotId.scheduleWeeks) ||
          currentAgendaTerm != term) {
        return;
      }
      if (!importedSchedule.value.hasData) {
        await reloadLocalCoreSlot(client, CoreSlotId.importedSchedule, epoch);
        if (!await current()) return;
      }
      if (!_ready(CoreSlotId.importedSchedule) || !_coversTerm(term)) {
        await refreshCoreSlot(
          CoreSlotId.importedSchedule,
          scopeKey: term,
          userInitiated: false,
        );
        if (!await current() || !_coversTerm(term)) return;
      }
    }
    if (await load(CoreSlotId.spocCourses)) rebuildCourseHubSnapshot();
  }

  bool hasCourseHubError() {
    final graduate = effectiveGraduate;
    return <CoreSlotId>[
      ...kCourseHubIndependentSlots,
      if (graduate == null) CoreSlotId.portalIdentity,
      if (graduate != true) ...[
        CoreSlotId.scheduleTerms,
        CoreSlotId.scheduleWeeks,
        ...kCourseHubAcademicDataSlots,
      ],
    ].any((id) => slotHasError(coreSlot(id).value));
  }

  Future<void> ensureCourseHubLoaded({
    AgendaService? agendaService,
    bool forceRefresh = false,
  }) async {
    final client = activeBridgeClient;
    if (isDisposed || client == null) return;
    final epoch = sessionGeneration;
    courseHubState.courseHubEntered = true;
    if (forceRefresh && hasCourseHubError()) {
      prepareManualRetry();
    }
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
      final knownTerm = activeTermCode;
      if (knownTerm != null && !forceRefresh) {
        // 学期已就绪时直接并发拉取整学期课表与课程数据，不串行卡在 scheduleTerms 后。
        academicTasks.addAll([
          _ensureCourseHubSlot(CoreSlotId.scheduleTerms, forceRefresh: false),
          _ensureCourseHubSlot(CoreSlotId.scheduleWeeks, forceRefresh: false),
          for (final id in kCourseHubAcademicDataSlots)
            _ensureCourseHubSlot(id, forceRefresh: false),
        ]);
      } else {
        await _ensureCourseHubSlot(
          CoreSlotId.scheduleTerms,
          forceRefresh: forceRefresh,
        );
        if (isDisposed || epoch != sessionGeneration) return;
        final selectedTerms = scheduleTerms.value.data?.data
            .where((t) => t.selected)
            .toList(growable: false);
        final hasUniqueTerm =
            selectedTerms != null && selectedTerms.length == 1;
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
          updatedAt: identity.fetchedAtTime,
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
      prepareRetry: false,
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
