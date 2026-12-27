import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

/// 组合首页来源与本地待办，保留上游来源各自的加载结果。
final class SessionHomeProjection {
  SessionHomeProjection(this._session, this._now) {
    _init();
  }

  final _dateRevision = ValueNotifier<int>(0);
  Timer? _boundaryTimer;
  String? _visibleDate;
  bool _visible = false;
  bool _backgrounded = false;
  bool _cacheCleared = false;
  final AppSession _session;
  final DateTime Function() _now;
  late final _store = _session.store;
  late final ComputedListenable<HomeState> homeState;
  late final ComputedListenable<SyncActivity> homeActivity;

  void _init() {
    final deps = <Listenable>[
      _dateRevision,
      _store.scheduleToday,
      _store.scheduleWeek,
      _store.scheduleWeeks,
      _store.importedSchedule,
      _store.homeTodos,
      _store.homeTodosReadiness,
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
    _store.scheduleToday.addListener(_onScheduleOrSigninChanged);
    _store.scheduleWeek.addListener(_onScheduleOrSigninChanged);
    _store.scheduleWeeks.addListener(_onScheduleOrSigninChanged);
    _store.importedSchedule.addListener(_onScheduleOrSigninChanged);
    _store.signinToday.addListener(_onScheduleOrSigninChanged);
  }

  void _onScheduleOrSigninChanged() {
    if (_visible && !_backgrounded) _scheduleNextBoundary();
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
    final campusNow = homeCampusTime(rawNow);
    final today = homeDateKey(campusNow);
    final scheduleState = _resolveScheduleState(campusNow, today);
    final scheduleSlot = scheduleState.slot;
    final scope = _session.accountScope.value;
    final allowYgdk = featureAudience(FeatureId.ygdk).matches(scope);
    final allowBykc = featureAudience(FeatureId.bykc).matches(scope);
    final allowCgyy = featureAudience(FeatureId.cgyy).matches(scope);
    final todosSlot = _store.homeTodos.value;
    final todoSources = <SlotState<dynamic>>[
      _store.spocAssignments.value,
      _store.judgeSummaries.value,
      if (allowYgdk) _store.ygdk.value,
      if (allowBykc) _store.bykcChosen.value,
      if (allowCgyy) _store.cgyyOrders.value,
      _store.signinToday.value,
      _store.exams.value,
      _store.scheduleWeeks.value,
    ];
    final slots = [...todoSources, todosSlot];
    final busy = slots.any((slot) => slot.isBusy);
    final weeks = _store.scheduleWeeks.value;
    final projectionFailure =
        todosSlot.issue ?? weeks.issue ?? weeks.data?.partialError;
    final readiness = _store.homeTodosReadiness.value;
    final projected = switch (readiness) {
      HomeTodosReadiness.cached => true,
      HomeTodosReadiness.settled || HomeTodosReadiness.failed => !busy,
      HomeTodosReadiness.waiting => false,
    };
    return HomeState(
      now: now,
      schedule: scheduleState,
      scheduleWeeks: _store.scheduleWeeks.value,
      spocAssignments: _store.spocAssignments.value,
      judgeSummaries: _store.judgeSummaries.value,
      ygdk: allowYgdk ? _store.ygdk.value : null,
      bykcChosen: allowBykc ? _store.bykcChosen.value : null,
      cgyyOrders: allowCgyy ? _store.cgyyOrders.value : null,
      signinToday: _store.signinToday.value,
      exams: _store.exams.value,
      todos: todosSlot.data ?? const <HomeTodo>[],
      projected: projected,
      hasCachedTodos: readiness == HomeTodosReadiness.cached,
      projectionFailure: projectionFailure ?? _sourceFailure(todoSources),
      busy: busy || _store.scheduleToday.value.isBusy,
      offline: _session.offline.value,
      refining: slots.any(
        (s) => s.activity == SyncActivity.silentRevalidating && s.hasData,
      ),
      updatedAt:
          todosSlot.updatedAt ??
          scheduleSlot.updatedAt ??
          scheduleSlot.data?.evidence?.fetchedAt,
    );
  }

  List<Week> _scheduleWeeks() {
    final weeks = _store.scheduleWeeks.value.data?.data;
    if (weeks != null && weeks.isNotEmpty) return weeks;
    final current = _store.bootstrapCurrentWeek;
    return current == null ? const <Week>[] : <Week>[current];
  }

  HomeScheduleState _resolveScheduleState(DateTime campusNow, String today) {
    final weeks = _scheduleWeeks();
    final (:slot, :week) = _todaySlot(today, campusNow, weeks);
    final todayRes = slot.data;
    final todayCourses = todayRes?.data.classes ?? const <TodayClass>[];
    final todayUpdatedAt = slot.updatedAt ?? todayRes?.evidence?.fetchedAt;
    final todayResolved =
        todayRes != null &&
        slot.issue == null &&
        todayRes.partialError == null &&
        todayRes.evidence?.complete != false &&
        slot.activity != SyncActivity.initialLoading &&
        (!slot.stale || todayUpdatedAt != null);
    final shouldRollover =
        todayResolved &&
        (todayCourses.isEmpty ||
            homeCoursesFinished(todayCourses, campusNow, campusNow));
    if (!shouldRollover) {
      return HomeScheduleState(date: today, slot: slot, week: week);
    }
    final tomorrowDate = DateTime(
      campusNow.year,
      campusNow.month,
      campusNow.day + 1,
    );
    final tomorrowKey = homeDateKey(tomorrowDate);
    final tomorrowWeek = homeWeekOn(weeks, tomorrowDate);
    final projected = _projectDaySchedule(
      campusNow: campusNow,
      targetDate: tomorrowDate,
      weeks: weeks,
      targetWeek: tomorrowWeek,
    );
    if (projected == null || projected.result.partialError != null) {
      return HomeScheduleState(date: today, slot: slot, week: week);
    }
    final todaySlot = _store.scheduleToday.value;
    final tomorrowSlot = SlotState<ReadResult<BridgeTodaySchedule>>(
      data: projected.result,
      activity: todaySlot.activity,
      updatedAt: projected.result.evidence?.fetchedAt ?? todayUpdatedAt,
      stale: todaySlot.stale,
    );
    return HomeScheduleState(
      date: tomorrowKey,
      slot: tomorrowSlot,
      week: projected.week,
      tomorrow: true,
      remote: true,
    );
  }

  ({ReadResult<BridgeTodaySchedule> result, Week week})? _projectDaySchedule({
    required DateTime campusNow,
    required DateTime targetDate,
    required List<Week> weeks,
    required Week? targetWeek,
  }) {
    final imported = _store.importedSchedule.value;
    if (imported.data case final hubWeeks? when hubWeeks.isNotEmpty) {
      final day = DateTime(targetDate.year, targetDate.month, targetDate.day);
      for (final hubWeek in hubWeeks) {
        final start = homeParseDate(hubWeek.week.startDate);
        final end = homeParseDate(hubWeek.week.endDate);
        if (start != null &&
            end != null &&
            !day.isBefore(start) &&
            !day.isAfter(end)) {
          final weekMeta = targetWeek ?? hubWeek.week;
          final weekly = ReadResult<WeeklySchedule>(
            data: hubWeek.schedule,
            evidence: DataEvidence(
              accountId: _session.localAccountId ?? '',
              origin: DataOrigin.persisted,
              fetchedAt: imported.updatedAt ?? campusNow,
              complete: true,
              savedForOffline: true,
            ),
          );
          return (
            result: homeProjectScheduleDay(weekly, weekMeta, targetDate),
            week: weekMeta,
          );
        }
      }
    }
    final weeklySlot = _store.scheduleWeek.value;
    final weeklyData = weeklySlot.data;
    final weeklyFetchedAt =
        weeklyData?.evidence?.fetchedAt ?? weeklySlot.updatedAt;
    final cachedWeek =
        weeklyData != null &&
            identical(weeklyData, _store.bootstrapWeekSchedule) &&
            _store.bootstrapCurrentWeek != null
        ? _store.bootstrapCurrentWeek
        : homeWeekOn(
            weeks,
            weeklyFetchedAt != null
                ? homeCampusTime(weeklyFetchedAt)
                : campusNow,
          );
    if (targetWeek != null &&
        cachedWeek != null &&
        cachedWeek.serialNumber == targetWeek.serialNumber &&
        weeklyData != null) {
      return (
        result: homeProjectScheduleDay(weeklyData, targetWeek, targetDate),
        week: targetWeek,
      );
    }
    return null;
  }

  ({SlotState<ReadResult<BridgeTodaySchedule>> slot, Week? week}) _todaySlot(
    String today,
    DateTime campusNow,
    List<Week> weeks,
  ) {
    final slot = _store.scheduleToday.value;
    final todayDate = DateTime(campusNow.year, campusNow.month, campusNow.day);
    final todayWeek = homeWeekOn(weeks, todayDate);
    final scopeDate = slot.data?.evidence?.scopeDate;
    final isCrossDay = slot.hasData && scopeDate != null && scopeDate != today;
    if (!slot.hasData || isCrossDay) {
      final projected = _projectDaySchedule(
        campusNow: campusNow,
        targetDate: todayDate,
        weeks: weeks,
        targetWeek: todayWeek,
      );
      if (projected != null && projected.result.partialError == null) {
        return (
          slot: SlotState<ReadResult<BridgeTodaySchedule>>(
            data: projected.result,
            activity: slot.activity,
            updatedAt:
                projected.result.evidence?.fetchedAt ??
                _store.importedSchedule.value.updatedAt ??
                _store.scheduleWeek.value.updatedAt,
            stale: true,
            issue: slot.issue,
          ),
          week: projected.week,
        );
      }
      if (isCrossDay) {
        return (
          slot: SlotState<ReadResult<BridgeTodaySchedule>>(
            activity: slot.activity,
            stale: !_session.offline.value,
            issue: slot.issue,
          ),
          week: todayWeek,
        );
      }
    }
    return (slot: slot, week: todayWeek);
  }

  UiError? _sourceFailure(List<SlotState<dynamic>> sources) {
    for (final source in sources) {
      final data = source.data;
      final dataError = switch (data) {
        ReadMetadata(:final partialError) => partialError,
        _ => null,
      };
      final issue = source.issue ?? (source.isBusy ? null : dataError);
      if (issue != null) return issue;
      if (!source.isBusy && slotReadEvidence(data)?.complete == false) {
        return const UiError(
          code: UbaaErrorCode.upstreamUnavailable,
          title: '待办来源不完整',
          message: '部分待办来源尚未读取完整。',
          retryable: true,
        );
      }
    }
    return null;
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
      _store.exams.value.activity,
      _store.scheduleWeeks.value.activity,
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

  Future<void> refresh() {
    if (_store.hasHomeError()) {
      _store.prepareManualRetry();
    }
    return Future.wait([
      _store.refreshCoreSlot(
        CoreSlotId.scheduleToday,
        userInitiated: true,
        forceRefresh: true,
        prepareRetry: false,
      ),
      _store.refreshCoreSlot(
        CoreSlotId.homeTodos,
        userInitiated: true,
        forceRefresh: true,
        prepareRetry: false,
      ),
    ]);
  }

  void onCacheCleared() {
    _cacheCleared = true;
    onVisibilityChanged(_visible);
  }

  void onBackgrounded() {
    _backgrounded = true;
    _boundaryTimer?.cancel();
    _boundaryTimer = null;
  }

  void onVisibilityChanged(bool visible) {
    final wasVisible = _visible;
    _visible = visible;
    _store.setHomeVisible(visible);
    _boundaryTimer?.cancel();
    _boundaryTimer = null;
    if (!visible) return;
    if (_cacheCleared) {
      _cacheCleared = false;
      unawaited(refresh());
      _scheduleNextBoundary();
    } else {
      _refreshVisibleHome();
      if (!wasVisible &&
          !_session.offline.value &&
          _store.scheduleToday.isStale(_now())) {
        unawaited(
          _store.refreshCoreSlot(
            CoreSlotId.scheduleToday,
            userInitiated: false,
            forceRefresh: false,
          ),
        );
      }
    }
  }

  void onForegroundResumed() {
    _backgrounded = false;
    if (!_visible) return;
    _refreshVisibleHome();
  }

  void _refreshVisibleHome() {
    _visibleDate = homeDateKey(homeCampusTime(_now()));
    _dateRevision.value++;
    unawaited(_store.recomputeHomeTodosLocal());
    _scheduleNextBoundary();
  }

  void _onBoundaryReached() {
    if (!_visible || _backgrounded) return;
    final today = homeDateKey(homeCampusTime(_now()));
    final state = _store.scheduleToday.value;
    final dayChanged = _visibleDate != null && _visibleDate != today;
    _visibleDate = today;
    _dateRevision.value++;
    unawaited(_store.recomputeHomeTodosLocal());
    final scopeDate = state.data?.evidence?.scopeDate;
    if (!_session.offline.value &&
        (dayChanged ||
            (state.hasData && scopeDate != null && scopeDate != today))) {
      unawaited(
        _store.refreshCoreSlot(
          CoreSlotId.scheduleToday,
          userInitiated: false,
          forceRefresh: false,
        ),
      );
    }
    _scheduleNextBoundary();
  }

  void _scheduleNextBoundary() {
    _boundaryTimer?.cancel();
    _boundaryTimer = null;
    if (!_visible || _backgrounded) return;
    final campusNow = homeCampusTime(_now());
    final today = homeDateKey(campusNow);
    final (:slot, week: _) = _todaySlot(today, campusNow, _scheduleWeeks());
    DateTime asFixedWallUtc(DateTime wall) => DateTime.utc(
      wall.year,
      wall.month,
      wall.day,
      wall.hour,
      wall.minute,
      wall.second,
      wall.millisecond,
      wall.microsecond,
    );
    final campusNowUtc = asFixedWallUtc(campusNow);
    var nextUtc = DateTime.utc(
      campusNow.year,
      campusNow.month,
      campusNow.day + 1,
    );
    void consider(DateTime candidate) {
      final candidateUtc = asFixedWallUtc(candidate);
      if (candidateUtc.isAfter(campusNowUtc) &&
          candidateUtc.isBefore(nextUtc)) {
        nextUtc = candidateUtc;
      }
    }

    for (final course in slot.data?.data.classes ?? const <TodayClass>[]) {
      final period = homeCoursePeriod(course.time, campusNow);
      if (period != null) {
        consider(period.start);
        consider(period.end);
      }
    }
    for (final course
        in _store.signinToday.value.data?.data ?? const <SigninClass>[]) {
      final range = homeCoursePeriod(
        '${course.classBeginTime}-${course.classEndTime}',
        campusNow,
      );
      if (range != null) {
        consider(range.start.subtract(const Duration(minutes: 10)));
        consider(range.start);
        consider(range.end);
      }
    }
    final delay = nextUtc.difference(campusNowUtc);
    _boundaryTimer = Timer(
      delay < const Duration(seconds: 1) ? const Duration(seconds: 1) : delay,
      _onBoundaryReached,
    );
  }

  void resetVisibility() {
    onVisibilityChanged(false);
    _visibleDate = null;
    _cacheCleared = false;
  }

  void dispose() {
    _store.scheduleToday.removeListener(_onScheduleOrSigninChanged);
    _store.scheduleWeek.removeListener(_onScheduleOrSigninChanged);
    _store.scheduleWeeks.removeListener(_onScheduleOrSigninChanged);
    _store.importedSchedule.removeListener(_onScheduleOrSigninChanged);
    _store.signinToday.removeListener(_onScheduleOrSigninChanged);
    resetVisibility();
    homeState.dispose();
    _dateRevision.dispose();
    homeActivity.dispose();
  }
}

const Map<FeatureId, CoreSlotId> homeCoreSlots = <FeatureId, CoreSlotId>{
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
