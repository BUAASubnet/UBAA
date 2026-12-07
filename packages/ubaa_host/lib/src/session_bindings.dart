import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'session_bindings_campus.dart';

export 'session_bindings_campus.dart' show slotToFeatureSnapshot;

final class _FeatureBinding {
  _FeatureBinding(
    this.feature,
    this.landingSlot,
    this.landingCoreId,
    this.notifier,
  ) : activeSlot = landingSlot,
      activeCoreId = landingCoreId;

  final FeatureId feature;
  final ResourceSlot<FeatureResult> landingSlot;
  final CoreSlotId? landingCoreId;
  final ValueNotifier<FeatureSnapshot> notifier;
  ResourceSlot<FeatureResult> activeSlot;
  CoreSlotId? activeCoreId;
  DynamicResourceKey? activeDynamicKey;
  FeatureQuery? activeQuery;
  int requestRevision = 0;
  VoidCallback? listener;
  VoidCallback? ygdkOverviewListener;
}

/// 将 [AppSession] 与 [ResourceStore] 投影为各标签页/卡片独立消费的局部 [ValueListenable]。
final class HostSessionBindings {
  HostSessionBindings({required AppSession session, DateTime Function()? now})
    : _session = session,
      _now = now ?? DateTime.now {
    _initHome();
    _initCourseHub();
    _initCampus();
    _initFeatures();
    _store.onBusinessCacheCleared = _onBusinessCacheCleared;
  }

  final AppSession _session;
  final DateTime Function() _now;
  bool _disposed = false;

  late final ComputedListenable<HomeState> homeState;
  late final ComputedListenable<SyncActivity> homeActivity;
  late final ComputedListenable<CourseHubSnapshot> courseHub;
  late final ComputedListenable<CampusAccountOverview> campusOverview;
  late final CampusAccountService campusAccountService;
  final ValueNotifier<int> agendaRevision = ValueNotifier<int>(0);
  int businessCacheEpoch = 0;
  AgendaService? _agendaService;
  final Map<FeatureId, ValueNotifier<FeatureSnapshot>> snapshotListenables = {};
  final Map<FeatureId, _FeatureBinding> _features = {};
  int _bykcWriteGeneration = 0;
  int _bykcChosenFetchedGeneration = 0;
  final Map<DynamicResourceKey, int> _bykcFetchedGenerations = {};

  void markBykcDynamicInvalidated() {
    _bykcWriteGeneration++;
  }

  ResourceStore get _store => _session.store;

  Map<FeatureId, FeatureSnapshot> get initialSnapshots => {
    for (final entry in snapshotListenables.entries)
      entry.key: entry.value.value,
  };

  void _initHome() {
    final deps = <Listenable>[
      _store.scheduleToday,
      _store.scheduleWeeks,
      _store.homeTodos,
      _store.spocAssignments,
      _store.judgeSummaries,
      _store.ygdk,
      _store.bykcChosen,
      _store.cgyyOrders,
      _store.signinToday,
      _store.exams,
      _session.offline,
      _session.accountScope,
    ];
    homeState = ComputedListenable<HomeState>(
      dependencies: deps,
      compute: _computeHomeState,
    );
    homeActivity = ComputedListenable<SyncActivity>(
      dependencies: deps,
      compute: _computeHomeActivity,
    );
  }

  HomeState _computeHomeState() {
    final rawNow = _now();
    // 按分钟对齐时间戳，避免毫秒跳变使 ComputedListenable 去重失效。
    final now = DateTime(
      rawNow.year,
      rawNow.month,
      rawNow.day,
      rawNow.hour,
      rawNow.minute,
    );
    final today = homeDateKey(homeCampusTime(rawNow));
    final scheduleSnap = slotToFeatureSnapshot(
      FeatureId.schedule,
      _store.scheduleToday.value,
    );
    final scope = _session.accountScope.value;
    final allowYgdk = featureAudience(FeatureId.ygdk).matches(scope);
    final allowBykc = featureAudience(FeatureId.bykc).matches(scope);
    final allowCgyy = featureAudience(FeatureId.cgyy).matches(scope);
    final rawSources = <FeatureId, FeatureSnapshot>{
      FeatureId.spoc: slotToFeatureSnapshot(
        FeatureId.spoc,
        _store.spocAssignments.value,
      ),
      FeatureId.judge: slotToFeatureSnapshot(
        FeatureId.judge,
        _store.judgeSummaries.value,
      ),
      if (allowYgdk)
        FeatureId.ygdk: slotToFeatureSnapshot(
          FeatureId.ygdk,
          _store.ygdk.value,
        ),
      if (allowBykc)
        FeatureId.bykc: slotToFeatureSnapshot(
          FeatureId.bykc,
          _store.bykcChosen.value,
        ),
      if (allowCgyy)
        FeatureId.cgyy: slotToFeatureSnapshot(
          FeatureId.cgyy,
          _store.cgyyOrders.value,
        ),
      FeatureId.signin: slotToFeatureSnapshot(
        FeatureId.signin,
        _store.signinToday.value,
      ),
      FeatureId.exam: slotToFeatureSnapshot(FeatureId.exam, _store.exams.value),
    };
    final todosSlot = _store.homeTodos.value;
    final sources = todosSlot.hasData
        ? <FeatureId, FeatureSnapshot>{
            for (final entry in rawSources.entries)
              entry.key: entry.value.status == FeatureLoadStatus.idle
                  ? entry.value.copyWith(status: FeatureLoadStatus.empty)
                  : entry.value,
          }
        : rawSources;
    final slots = [
      _store.scheduleToday.value,
      _store.homeTodos.value,
      _store.spocAssignments.value,
      _store.judgeSummaries.value,
      if (allowYgdk) _store.ygdk.value,
      if (allowBykc) _store.bykcChosen.value,
      if (allowCgyy) _store.cgyyOrders.value,
      _store.signinToday.value,
    ];
    final projected =
        todosSlot.hasData ||
        todosSlot.issue != null ||
        (!slots.any((s) => s.isBusy) &&
            todosSlot.activity == SyncActivity.idle);
    DateTime? latest;
    for (final slot in [
      ...slots,
      _store.exams.value,
      _store.scheduleWeeks.value,
    ]) {
      final t = slot.updatedAt;
      if (t != null && (latest == null || t.isAfter(latest))) {
        latest = t;
      }
    }
    return HomeState(
      now: now,
      sources: sources,
      schedule: HomeScheduleState(date: today, snapshot: scheduleSnap),
      week: _store.scheduleWeeks.value.data,
      todos: todosSlot.data ?? const <HomeTodo>[],
      projected: projected,
      projectionFailure: todosSlot.issue,
      busy: slots.any((s) => s.isBusy),
      offline: _session.offline.value,
      refining: slots.any(
        (s) => s.activity == SyncActivity.silentRevalidating && s.hasData,
      ),
      updatedAt: latest,
    );
  }

  SyncActivity _computeHomeActivity() {
    final scope = _session.accountScope.value;
    final activities = [
      _store.scheduleToday.value.activity,
      _store.homeTodos.value.activity,
      _store.spocAssignments.value.activity,
      _store.judgeSummaries.value.activity,
      if (featureAudience(FeatureId.ygdk).matches(scope))
        _store.ygdk.value.activity,
      if (featureAudience(FeatureId.bykc).matches(scope))
        _store.bykcChosen.value.activity,
      if (featureAudience(FeatureId.cgyy).matches(scope))
        _store.cgyyOrders.value.activity,
      _store.signinToday.value.activity,
      for (final binding in _features.values)
        if (binding.activeSlot.value.activity == SyncActivity.userRefreshing)
          SyncActivity.userRefreshing,
    ];
    if (activities.contains(SyncActivity.userRefreshing)) {
      return SyncActivity.userRefreshing;
    }
    if (activities.contains(SyncActivity.initialLoading)) {
      return SyncActivity.initialLoading;
    }
    if (activities.contains(SyncActivity.silentRevalidating)) {
      return SyncActivity.silentRevalidating;
    }
    return SyncActivity.idle;
  }

  void _initCourseHub() {
    courseHub = ComputedListenable<CourseHubSnapshot>(
      dependencies: [_store.courseHub],
      compute: () =>
          _store.courseHub.value.data ?? const CourseHubSnapshot(sources: {}),
      equals: courseHubSameContent,
    );
  }

  void _initCampus() {
    campusOverview = ComputedListenable<CampusAccountOverview>(
      dependencies: [
        _store.portalIdentity,
        _store.campusProfile,
        _store.campusMetrics,
        _store.networkUsage,
      ],
      compute: _computeCampusOverview,
    );
    campusAccountService = StoreCampusAccountService(_session, _now);
  }

  CampusAccountOverview _computeCampusOverview() {
    final portalSlot = _store.portalIdentity.value;
    final profileSlot = _store.campusProfile.value;
    final metricsSlot = _store.campusMetrics.value;
    final networkSlot = _store.networkUsage.value;
    final user = profileSlot.data;
    final hasMeaningfulProfile =
        user != null &&
        ((user.idCardTypeName?.trim().isNotEmpty == true) ||
            (user.department?.trim().isNotEmpty == true));
    final fallbackIdentity = hasMeaningfulProfile
        ? PortalIdentity(
            identity: user.idCardTypeName?.trim() ?? '',
            department: user.department?.trim() ?? '',
            fetchedAt: profileSlot.updatedAt ?? _now(),
          )
        : null;
    final identity =
        (portalSlot.data != null ||
            portalSlot.isBusy ||
            portalSlot.issue != null)
        ? _toCampusSection(portalSlot.data ?? fallbackIdentity, portalSlot)
        : _toCampusSection(fallbackIdentity, profileSlot);
    final metrics = _toCampusSection(metricsSlot.data, metricsSlot);
    final network = _toCampusSection(networkSlot.data, networkSlot);
    return CampusAccountOverview(
      identity: identity,
      metrics: metrics,
      network: network,
    );
  }

  CampusSection<T> _toCampusSection<T>(T? data, SlotState<dynamic> slot) {
    if (slot.isBusy && data == null) return const CampusSection.loading();
    if (slot.issue != null) {
      return CampusSection.failed(slot.issue!.message, data, slot.issue!.code);
    }
    if (slot.isBusy && data != null) return CampusSection.loading(data);
    if (data != null) return CampusSection.ready(data);
    return const CampusSection.idle();
  }

  void _initFeatures() {
    for (final feature in FeatureId.values) {
      final coreId = _coreSlotForFeature(feature);
      final slot = coreId == null
          ? ResourceSlot<FeatureResult>(
              staleTime: const Duration(minutes: 4),
              backing: ResourceBacking.memoryOnly,
            )
          : _store.coreSlot(coreId) as ResourceSlot<FeatureResult>;
      final notifier = ValueNotifier<FeatureSnapshot>(
        slotToFeatureSnapshot(feature, slot.value),
      );
      final binding = _FeatureBinding(feature, slot, coreId, notifier);
      void onChanged() {
        if (_disposed) return;
        binding.notifier.value = _projectBindingSnapshot(feature, binding);
      }

      binding.listener = onChanged;
      slot.addListener(onChanged);
      _features[feature] = binding;
      snapshotListenables[feature] = notifier;
    }
  }

  FeatureSnapshot _projectBindingSnapshot(
    FeatureId feature,
    _FeatureBinding binding,
  ) {
    final base = slotToFeatureSnapshot(
      feature,
      binding.activeSlot.value,
      query: binding.activeQuery,
      requestRevision: binding.requestRevision,
    );
    final projected =
        feature == FeatureId.ygdk &&
            binding.activeDynamicKey is YgdkRecordsKey &&
            base.overview is! YgdkOverview
        ? _mergeYgdkOverviewSnapshot(
            base,
            binding.activeDynamicKey! as YgdkRecordsKey,
          )
        : base;
    return applyFeatureViewFilter(projected, binding.activeQuery);
  }

  FeatureSnapshot _mergeYgdkOverviewSnapshot(
    FeatureSnapshot base,
    YgdkRecordsKey key,
  ) {
    final baseResult = _store.ygdk.value.data;
    final baseOverview = baseResult?.overview;
    if (baseOverview is! YgdkOverview) return base;
    final YgdkHomeRecords? records;
    if (base.status == FeatureLoadStatus.failure) {
      records = YgdkHomeRecords(
        page: key.page,
        size: key.size,
        classifyId: key.classifyId,
        errorCode: base.error?.code ?? UbaaErrorCode.internalError,
      );
    } else if (base.status == FeatureLoadStatus.success ||
        base.status == FeatureLoadStatus.empty ||
        base.status == FeatureLoadStatus.stale) {
      records = YgdkHomeRecords(
        page: base.pagination?.page ?? key.page,
        size: base.pagination?.size ?? key.size,
        total: base.pagination?.total,
        hasMore: base.pagination?.hasMore,
        classifyId: key.classifyId,
        evidence: base.evidence,
        content: base.details
            .map((d) => d.presentation)
            .whereType<YgdkRecordPresentation>()
            .toList(growable: false),
      );
    } else {
      records = null;
    }
    return base.copyWith(
      overview: YgdkOverview(
        termId: baseOverview.termId,
        termName: baseOverview.termName,
        termCount: baseOverview.termCount,
        termTarget: baseOverview.termTarget,
        weekCount: baseOverview.weekCount,
        weekTarget: baseOverview.weekTarget,
        monthCount: baseOverview.monthCount,
        monthTarget: baseOverview.monthTarget,
        dayCount: baseOverview.dayCount,
        goodCount: baseOverview.goodCount,
        classifyId: baseOverview.classifyId,
        classifyName: baseOverview.classifyName,
        defaultItemId: baseOverview.defaultItemId,
        defaultItemName: baseOverview.defaultItemName,
        records: records,
      ),
      details: baseResult?.details ?? base.details,
    );
  }

  CoreSlotId? _coreSlotForFeature(FeatureId feature) => switch (feature) {
    FeatureId.schedule => CoreSlotId.scheduleToday,
    FeatureId.exam => CoreSlotId.exams,
    FeatureId.grades => CoreSlotId.grades,
    FeatureId.bykc => null,
    FeatureId.cgyy || FeatureId.hangzhouCgyy => null,
    FeatureId.spoc => CoreSlotId.spocAssignments,
    FeatureId.judge => CoreSlotId.judgeSummaries,
    FeatureId.ygdk => CoreSlotId.ygdk,
    FeatureId.evaluation => CoreSlotId.evaluation,
    FeatureId.signin => CoreSlotId.signinToday,
    FeatureId.libbook || FeatureId.classroom => null,
  };

  static String _formatExplicitDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  (CoreSlotId?, DynamicResourceKey?) _resolveQueryTarget(
    FeatureId feature,
    FeatureQuery query,
  ) {
    // 显式日历选日直接使用选中的年月日，避免 UTC+9..+14 换算至东八区时出现 -1 天偏移。
    final today = query.date != null
        ? _formatExplicitDate(query.date!)
        : homeDateKey(homeCampusTime(_now()));
    return switch (feature) {
      FeatureId.schedule => _resolveScheduleTarget(query),
      FeatureId.exam => _resolveExamTarget(query),
      FeatureId.grades => _resolveGradesTarget(query),
      FeatureId.bykc => _resolveBykcTarget(query),
      FeatureId.cgyy ||
      FeatureId.hangzhouCgyy => _resolveCgyyTarget(feature, query, today),
      FeatureId.libbook => _resolveLibbookTarget(query, today),
      FeatureId.classroom => (
        null,
        ClassroomsKey(campus: query.campus ?? 1, date: today),
      ),
      FeatureId.spoc =>
        query.assignmentId != null
            ? (null, SpocDetailKey(query.assignmentId!))
            : (CoreSlotId.spocAssignments, null),
      FeatureId.judge =>
        query.courseId != null && query.assignmentId != null
            ? (
                null,
                JudgeDetailKey(
                  courseId: query.courseId!,
                  assignmentId: query.assignmentId!,
                ),
              )
            : (query.includeExpired
                  ? (null, const JudgeSummariesKey(includeExpired: true))
                  : (CoreSlotId.judgeSummaries, null)),
      FeatureId.ygdk => _resolveYgdkTarget(query),
      FeatureId.evaluation => (CoreSlotId.evaluation, null),
      FeatureId.signin => (CoreSlotId.signinToday, null),
    };
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveScheduleTarget(
    FeatureQuery query,
  ) {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return (CoreSlotId.scheduleTerms, null);
    }
    if (query.view == FeatureQueryView.scheduleWeeks) {
      final term = query.term?.trim();
      if (term != null && term.isNotEmpty) {
        return (null, ScheduleWeeksKey(term));
      }
      return (CoreSlotId.scheduleWeeks, null);
    }
    if (query.view == FeatureQueryView.scheduleWeek &&
        query.term != null &&
        query.week != null) {
      if (_isSharedCurrentScheduleWeek(query.term!, query.week!)) {
        return (CoreSlotId.scheduleWeek, null);
      }
      return (null, ScheduleWeekKey(term: query.term!, week: query.week!));
    }
    return (CoreSlotId.scheduleToday, null);
  }

  bool _isSharedCurrentScheduleWeek(String term, int week) {
    final slot = _store.scheduleWeek.value;
    if (!slot.hasData && !slot.isBusy) return false;
    final terms = _store.scheduleTerms.value.data;
    final selectedTerms = terms?.details
        .map((d) => d.presentation)
        .whereType<TermPresentation>()
        .where((t) => t.selected)
        .toList(growable: false);
    if (selectedTerms == null ||
        selectedTerms.length != 1 ||
        selectedTerms.single.code != term) {
      return false;
    }
    final weeks =
        _store.dynamicSlot<FeatureResult>(ScheduleWeeksKey(term)).value.data ??
        _store.scheduleWeeks.value.data;
    final currentWeeks = weeks?.details
        .map((d) => d.presentation)
        .whereType<WeekPresentation>()
        .where((w) => w.current)
        .toList(growable: false);
    return currentWeeks != null &&
        currentWeeks.length == 1 &&
        currentWeeks.single.number == week;
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveExamTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.examTerms) {
      return (CoreSlotId.examTerms, null);
    }
    if (query.term != null) {
      return (null, ExamArrangementKey(query.term!));
    }
    return (CoreSlotId.exams, null);
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveGradesTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.gradesTerms) {
      return (CoreSlotId.scheduleTerms, null);
    }
    if (query.view == FeatureQueryView.gradesOverview) {
      return (null, const GradesOverviewKey());
    }
    if (query.term != null) {
      return (null, GradesTermKey(query.term!));
    }
    return (CoreSlotId.grades, null);
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveBykcTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.bykcStatistics) {
      return (null, const BykcStatisticsKey());
    }
    if (query.view == FeatureQueryView.bykcProfile) {
      return (null, const BykcProfileKey());
    }
    if (query.view == FeatureQueryView.bykcChosenCourses) {
      if (query.courseId != null) {
        return (null, BykcChosenDetailKey(int.tryParse(query.courseId!) ?? 0));
      }
      return (CoreSlotId.bykcChosen, null);
    }
    if (query.courseId != null) {
      return (
        null,
        BykcCourseDetailKey(
          courseId: int.tryParse(query.courseId!) ?? 0,
          full: query.view == FeatureQueryView.bykcDetail,
        ),
      );
    }
    return (
      null,
      BykcCoursesKey(
        page: query.page <= 0 ? 1 : query.page,
        size: query.size <= 0 ? 8 : query.size,
        all: true,
      ),
    );
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveCgyyTarget(
    FeatureId feature,
    FeatureQuery query,
    String today,
  ) {
    final hangzhou = feature == FeatureId.hangzhouCgyy;
    if (query.view == FeatureQueryView.summary) {
      return (null, CgyySitesKey(hangzhou: hangzhou));
    }
    if (query.view == FeatureQueryView.cgyyDayInfo) {
      return (
        null,
        CgyyDayKey(siteId: query.siteId ?? 0, date: today, hangzhou: hangzhou),
      );
    }
    if (query.view == FeatureQueryView.cgyyOrderDetail &&
        query.orderId != null) {
      return (null, CgyyOrderDetailKey(query.orderId!));
    }
    return (
      null,
      CgyyOrdersKey(
        page: query.page,
        size: query.size <= 0 ? 20 : query.size,
        hangzhou: hangzhou,
      ),
    );
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveLibbookTarget(
    FeatureQuery query,
    String today,
  ) {
    if (query.view == FeatureQueryView.libbookAreas &&
        query.premisesId != null) {
      return (
        null,
        LibbookAreasKey(
          premisesId: query.premisesId!,
          storeyId: query.storeyId,
          day: today,
        ),
      );
    }
    if (query.view == FeatureQueryView.libbookAreaDetail &&
        query.areaId != null) {
      return (null, LibbookAreaDetailKey(query.areaId!));
    }
    if (query.view == FeatureQueryView.libbookSeats &&
        query.areaId != null &&
        query.startTime != null &&
        query.endTime != null) {
      return (
        null,
        LibbookSeatsKey(
          areaId: query.areaId!,
          day: today,
          segment: query.segment ?? '',
          startTime: query.startTime!,
          endTime: query.endTime!,
        ),
      );
    }
    if (query.view == FeatureQueryView.libbookBookings) {
      return (
        null,
        LibbookBookingsKey(
          page: query.page <= 0 ? 1 : query.page,
          limit: query.size <= 0 ? 20 : query.size,
        ),
      );
    }
    return (null, LibbookLibrariesKey(today));
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveYgdkTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.ygdkRecords ||
        query.view == FeatureQueryView.summary) {
      return (
        null,
        YgdkRecordsKey(
          classifyId: query.siteId,
          page: query.page <= 0 ? 1 : query.page,
          size: query.size <= 0 ? 20 : query.size,
        ),
      );
    }
    return (CoreSlotId.ygdk, null);
  }

  Future<void> onFeatureQuery(FeatureId feature, FeatureQuery query) =>
      _runFeatureQuery(feature, query, recordQuery: true);

  /// 从二级/动态子页返回一级着陆页时，切回主槽位并释放动态槽监听（触发 60s 回收）。
  void returnFeatureToLanding(FeatureId feature, {required bool reload}) {
    if (_disposed) return;
    final binding = _features[feature];
    if (binding == null) return;
    if (!identical(binding.activeSlot, binding.landingSlot)) {
      binding.activeSlot.removeListener(binding.listener!);
      binding.activeSlot = binding.landingSlot;
      binding.landingSlot.addListener(binding.listener!);
    }
    if (binding.ygdkOverviewListener case final overviewListener?) {
      _store.ygdk.removeListener(overviewListener);
      binding.ygdkOverviewListener = null;
    }
    if (binding.landingCoreId == null) {
      return;
    }
    binding.activeCoreId = binding.landingCoreId;
    binding.activeDynamicKey = null;
    binding.activeQuery = null;
    binding.requestRevision++;
    binding.notifier.value = _projectBindingSnapshot(feature, binding);
    if (reload) {
      unawaited(
        _store.refreshCoreSlot(
          binding.landingCoreId!,
          userInitiated: false,
          forceRefresh: true,
        ),
      );
    }
  }

  /// 退出功能页时对非在途动态槽位解绑监听器（启动 60s 回收），同时保留既有快照与在途请求供返回重进衔接。
  void onExitFeature(FeatureId feature) {
    if (_disposed) return;
    final binding = _features[feature];
    if (binding == null ||
        binding.activeDynamicKey == null ||
        binding.activeSlot.hasInFlight) {
      return;
    }
    if (!identical(binding.activeSlot, binding.landingSlot) &&
        binding.listener != null) {
      binding.activeSlot.removeListener(binding.listener!);
      binding.activeSlot = binding.landingSlot;
      binding.landingSlot.addListener(binding.listener!);
    }
    if (binding.ygdkOverviewListener case final overviewListener?) {
      _store.ygdk.removeListener(overviewListener);
      binding.ygdkOverviewListener = null;
    }
  }

  Future<void> _runFeatureQuery(
    FeatureId feature,
    FeatureQuery query, {
    required bool recordQuery,
  }) async {
    if (_disposed) return;
    final binding = _features[feature];
    if (binding == null) return;
    final (coreId, dynamicKey) = _resolveQueryTarget(feature, query);
    final nextSlot = dynamicKey != null
        ? _store.dynamicSlot<FeatureResult>(dynamicKey)
        : (coreId != null
              ? _store.coreSlot(coreId) as ResourceSlot<FeatureResult>
              : binding.activeSlot);
    if (!identical(binding.activeSlot, nextSlot)) {
      binding.activeSlot.removeListener(binding.listener!);
      binding.activeSlot = nextSlot;
      nextSlot.addListener(binding.listener!);
    }
    binding.activeCoreId = dynamicKey == null ? coreId : null;
    binding.activeDynamicKey = dynamicKey;
    if (dynamicKey is YgdkRecordsKey) {
      if (binding.ygdkOverviewListener == null) {
        binding.ygdkOverviewListener = binding.listener;
        _store.ygdk.addListener(binding.ygdkOverviewListener!);
      }
    } else if (binding.ygdkOverviewListener case final overviewListener?) {
      _store.ygdk.removeListener(overviewListener);
      binding.ygdkOverviewListener = null;
    }
    if (recordQuery) binding.activeQuery = query;
    binding.requestRevision++;
    binding.notifier.value = _projectBindingSnapshot(feature, binding);
    if (dynamicKey != null) {
      final isBykcKey =
          dynamicKey is BykcCoursesKey ||
          dynamicKey is BykcCourseDetailKey ||
          dynamicKey is BykcChosenDetailKey ||
          dynamicKey is BykcStatisticsKey ||
          dynamicKey is BykcProfileKey;
      final staleAfterWrite =
          isBykcKey &&
          (_bykcFetchedGenerations[dynamicKey] ?? 0) < _bykcWriteGeneration;
      if (isBykcKey) {
        _bykcFetchedGenerations[dynamicKey] = _bykcWriteGeneration;
      }
      if (feature == FeatureId.ygdk &&
          dynamicKey is YgdkRecordsKey &&
          (_store.ygdk.value.data == null || query.fullRefresh)) {
        await Future.wait<void>([
          _store.refreshCoreSlot(
            CoreSlotId.ygdk,
            userInitiated: query.fullRefresh,
            forceRefresh: query.fullRefresh,
          ),
          _store.refreshDynamicSlot<FeatureResult>(
            dynamicKey,
            userInitiated: query.fullRefresh,
            forceRefresh: query.fullRefresh || staleAfterWrite,
          ),
        ]);
      } else {
        await _store.refreshDynamicSlot<FeatureResult>(
          dynamicKey,
          userInitiated: query.fullRefresh,
          forceRefresh: query.fullRefresh || staleAfterWrite,
        );
      }
    } else if (coreId != null) {
      final staleAfterWrite =
          coreId == CoreSlotId.bykcChosen &&
          _bykcChosenFetchedGeneration < _bykcWriteGeneration;
      if (coreId == CoreSlotId.bykcChosen) {
        _bykcChosenFetchedGeneration = _bykcWriteGeneration;
      }
      await _store.refreshCoreSlot(
        coreId,
        userInitiated: query.fullRefresh,
        forceRefresh: query.fullRefresh || staleAfterWrite,
      );
    }
  }

  static const Map<FeatureId, CoreSlotId> _homeCoreSlots =
      <FeatureId, CoreSlotId>{
        FeatureId.schedule: CoreSlotId.scheduleToday,
        FeatureId.spoc: CoreSlotId.spocAssignments,
        FeatureId.judge: CoreSlotId.judgeSummaries,
        FeatureId.ygdk: CoreSlotId.ygdk,
        FeatureId.bykc: CoreSlotId.bykcChosen,
        FeatureId.cgyy: CoreSlotId.cgyyOrders,
        FeatureId.signin: CoreSlotId.signinToday,
        FeatureId.exam: CoreSlotId.exams,
        FeatureId.evaluation: CoreSlotId.evaluation,
        FeatureId.grades: CoreSlotId.grades,
      };

  Future<void> onRetryFeature(FeatureId feature) async {
    if (_disposed) return;
    final binding = _features[feature];
    if (binding == null) return;
    if (binding.activeDynamicKey case final key?) {
      if (feature == FeatureId.ygdk && key is YgdkRecordsKey) {
        await Future.wait<void>([
          _store.refreshCoreSlot(
            CoreSlotId.ygdk,
            userInitiated: true,
            forceRefresh: true,
          ),
          _store.refreshDynamicSlot<FeatureResult>(
            key,
            userInitiated: true,
            forceRefresh: true,
          ),
        ]);
        return;
      }
      await _store.refreshDynamicSlot<FeatureResult>(
        key,
        userInitiated: true,
        forceRefresh: true,
      );
      return;
    }
    final coreId = binding.activeCoreId;
    if (coreId != null) {
      await _store.refreshCoreSlot(
        coreId,
        userInitiated: true,
        forceRefresh: true,
      );
      return;
    }
    await _runFeatureQuery(
      feature,
      binding.activeQuery ?? const FeatureQuery(),
      recordQuery: binding.activeQuery != null,
    );
  }

  Future<void> refreshHome() => Future.wait([
    _store.refreshCoreSlot(
      CoreSlotId.scheduleToday,
      userInitiated: true,
      forceRefresh: true,
    ),
    _store.refreshCoreSlot(
      CoreSlotId.homeTodos,
      userInitiated: true,
      forceRefresh: true,
    ),
  ]);

  Future<void> refreshHomeSource(FeatureId feature) async {
    if (_disposed) return;
    final coreId = _homeCoreSlots[feature];
    if (coreId != null) {
      await _store.refreshCoreSlot(
        coreId,
        userInitiated: true,
        forceRefresh: true,
      );
      return;
    }
    await onRetryFeature(feature);
  }

  Future<void> refreshCourseHub() => _store.ensureCourseHubLoaded(
    agendaService: _agendaService,
    forceRefresh: true,
  );

  void onNeedCourseHub() {
    if (_disposed) return;
    unawaited(_store.ensureCourseHubLoaded(agendaService: _agendaService));
  }

  void onLeaveCourseHub() {}

  Future<void> setCourseHubJudgeLink(
    String courseKey,
    String judgeCourseId,
    bool linked,
  ) => _store.setCourseHubJudgeLink(courseKey, judgeCourseId, linked);

  void onAgendaStoreOpened(AgendaService? service) {
    if (_disposed) return;
    _agendaService = service;
    agendaRevision.value++;
    unawaited(_store.recomputeHomeTodosLocal());
    if (service != null) {
      unawaited(_store.refreshCourseHubLocalTodos(service));
    }
  }

  void notifyAgendaChanged() {
    if (_disposed) return;
    agendaRevision.value++;
    unawaited(_store.recomputeHomeTodosLocal());
    unawaited(_store.refreshCourseHubLocalTodos(_agendaService));
  }

  Future<void> ensureAgendaSchedule() async {
    if (_disposed) return;
    final now = _now();
    final tasks = <Future<void>>[
      if (!_store.scheduleTerms.value.hasData ||
          _store.scheduleTerms.value.stale ||
          _store.scheduleTerms.isStale(now))
        _store.refreshCoreSlot(CoreSlotId.scheduleTerms, userInitiated: false),
      if (!_store.scheduleWeeks.value.hasData ||
          _store.scheduleWeeks.value.stale ||
          _store.scheduleWeeks.isStale(now))
        _store.refreshCoreSlot(CoreSlotId.scheduleWeeks, userInitiated: false),
      if (!_store.scheduleWeek.value.hasData ||
          _store.scheduleWeek.value.stale ||
          _store.scheduleWeek.isStale(now))
        _store.refreshCoreSlot(CoreSlotId.scheduleWeek, userInitiated: false),
    ];
    if (tasks.isEmpty) return;
    await Future.wait<void>(tasks);
    if (!_disposed) agendaRevision.value++;
  }

  void _onBusinessCacheCleared() {
    if (_disposed) return;
    businessCacheEpoch++;
    agendaRevision.value++;
    _bykcFetchedGenerations.clear();
    for (final binding in _features.values) {
      if (binding.activeDynamicKey case final key?) {
        final nextSlot = _store.dynamicSlot<FeatureResult>(key);
        if (!identical(binding.activeSlot, nextSlot)) {
          binding.activeSlot.removeListener(binding.listener!);
          binding.activeSlot = nextSlot;
          nextSlot.addListener(binding.listener!);
          binding.notifier.value = _projectBindingSnapshot(
            binding.feature,
            binding,
          );
        }
      }
    }
  }

  Future<List<LibraryLoan>> readLibraryLoans() async {
    const key = LibraryLoansKey();
    await _store.refreshDynamicSlot<List<LibraryLoan>>(
      key,
      userInitiated: true,
      forceRefresh: true,
    );
    final slot = _store.dynamicSlot<List<LibraryLoan>>(key).value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const <LibraryLoan>[];
  }

  Future<CacheClearOutcome> clearBusinessCache(String accountId) =>
      _session.clearBusinessCache();

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _store.onBusinessCacheCleared = null;
    for (final binding in _features.values) {
      if (binding.listener case final listener?) {
        binding.activeSlot.removeListener(listener);
      }
      if (binding.ygdkOverviewListener case final overviewListener?) {
        _store.ygdk.removeListener(overviewListener);
      }
      if (binding.landingCoreId == null && !binding.landingSlot.isDisposed) {
        binding.landingSlot.dispose();
      }
      binding.notifier.dispose();
    }
    _features.clear();
    snapshotListenables.clear();
    agendaRevision.dispose();
    homeState.dispose();
    homeActivity.dispose();
    courseHub.dispose();
    campusOverview.dispose();
  }
}
