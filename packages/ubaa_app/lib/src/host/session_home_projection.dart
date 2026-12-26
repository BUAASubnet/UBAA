import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

import 'session_bindings_campus.dart';

/// 组合首页来源与本地待办，保留上游来源各自的加载结果。
final class SessionHomeProjection {
  SessionHomeProjection(
    this._session,
    this._now,
    List<Listenable> features,
    this._featureActivities,
  ) {
    _init(features);
  }

  final _dateRevision = ValueNotifier<int>(0);
  Timer? _boundaryTimer;
  String? _visibleDate;
  bool _visible = false;
  bool _backgrounded = false;
  bool _cacheCleared = false;
  final AppSession _session;
  final DateTime Function() _now;
  final Iterable<SyncActivity> Function() _featureActivities;
  late final _store = _session.store;
  late final ComputedListenable<HomeState> homeState;
  late final ComputedListenable<SyncActivity> homeActivity;

  void _init(List<Listenable> features) {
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
      dependencies: [...deps, ...features],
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
    final scheduleSnap = scheduleState.snapshot;
    final scope = _session.accountScope.value;
    final allowYgdk = featureAudience(FeatureId.ygdk).matches(scope);
    final allowBykc = featureAudience(FeatureId.bykc).matches(scope);
    final allowCgyy = featureAudience(FeatureId.cgyy).matches(scope);
    final rawSources = <FeatureId, FeatureSnapshot>{
      FeatureId.spoc: readResultSlotToStatusSnapshot<SpocAssignments>(
        FeatureId.spoc,
        _store.spocAssignments.value,
        isEmpty: (data) => data.assignments.isEmpty,
      ),
      FeatureId.judge:
          readResultSlotToStatusSnapshot<List<JudgeAssignmentSummary>>(
            FeatureId.judge,
            _store.judgeSummaries.value,
            isEmpty: (items) => items.isEmpty,
          ),
      if (allowYgdk)
        FeatureId.ygdk: readResultSlotToStatusSnapshot<YgdkOverview>(
          FeatureId.ygdk,
          _store.ygdk.value,
          isEmpty: (_) => false,
        ),
      if (allowBykc)
        FeatureId.bykc: readResultSlotToStatusSnapshot<List<BykcChosenCourse>>(
          FeatureId.bykc,
          _store.bykcChosen.value,
          isEmpty: (courses) => courses.isEmpty,
        ),
      if (allowCgyy)
        FeatureId.cgyy: readResultSlotToStatusSnapshot<CgyyOrdersPage>(
          FeatureId.cgyy,
          _store.cgyyOrders.value,
          isEmpty: (page) => page.content.isEmpty,
        ),
      FeatureId.signin: readResultSlotToStatusSnapshot<List<SigninClass>>(
        FeatureId.signin,
        _store.signinToday.value,
        isEmpty: (courses) => courses.isEmpty,
      ),
      FeatureId.exam: readResultSlotToStatusSnapshot<ExamArrangement>(
        FeatureId.exam,
        _store.exams.value,
        isEmpty: (arrangement) => arrangement.isEmpty,
      ),
    };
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
        todosSlot.issue ?? weeks.issue ?? weeks.data?.error;
    final readiness = _store.homeTodosReadiness.value;
    final projected = switch (readiness) {
      HomeTodosReadiness.cached => true,
      HomeTodosReadiness.settled || HomeTodosReadiness.failed => !busy,
      HomeTodosReadiness.waiting => false,
    };
    return HomeState(
      now: now,
      sources: rawSources,
      schedule: scheduleState,
      week: _store.scheduleWeeks.value.data,
      spocAssignments: _store.spocAssignments.value,
      ygdk: allowYgdk ? _store.ygdk.value : null,
      todos: todosSlot.data ?? const <HomeTodo>[],
      projected: projected,
      hasCachedTodos: readiness == HomeTodosReadiness.cached,
      projectionFailure: projectionFailure ?? _sourceFailure(todoSources),
      busy: busy || _store.scheduleToday.value.isBusy,
      offline: _session.offline.value,
      refining: slots.any(
        (s) => s.activity == SyncActivity.silentRevalidating && s.hasData,
      ),
      updatedAt: todosSlot.updatedAt ?? scheduleSnap.updatedAt,
    );
  }

  List<WeekPresentation> _scheduleWeeks() =>
      _store.scheduleWeeks.value.data?.details
          .map((d) => d.presentation)
          .whereType<WeekPresentation>()
          .toList(growable: false) ??
      const <WeekPresentation>[];

  HomeScheduleState _resolveScheduleState(DateTime campusNow, String today) {
    final weeks = _scheduleWeeks();
    final todaySnap = _todaySnapshot(today, campusNow, weeks);
    final todayCourses = todaySnap.details
        .where((d) => d.presentation is TodayCoursePresentation)
        .toList(growable: false);
    final todayResolved =
        todaySnap.error == null &&
        todaySnap.evidence?.complete != false &&
        (todaySnap.status == FeatureLoadStatus.success ||
            todaySnap.status == FeatureLoadStatus.empty ||
            (todaySnap.status == FeatureLoadStatus.stale &&
                todaySnap.updatedAt != null));
    final shouldRollover =
        todayResolved &&
        (todayCourses.isEmpty ||
            homeCoursesFinished(todayCourses, campusNow, campusNow));
    if (!shouldRollover) {
      return HomeScheduleState(date: today, snapshot: todaySnap);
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
    if (projected == null || projected.error != null) {
      return HomeScheduleState(date: today, snapshot: todaySnap);
    }
    final todaySlot = _store.scheduleToday.value;
    final tomorrowSnap = slotToFeatureSnapshot(
      FeatureId.schedule,
      SlotState<FeatureResult>(
        data: projected,
        activity: todaySlot.activity,
        updatedAt: projected.evidence?.fetchedAt ?? todaySnap.updatedAt,
        stale: todaySlot.stale,
      ),
    );
    return HomeScheduleState(
      date: tomorrowKey,
      tomorrow: true,
      remote: true,
      snapshot: tomorrowSnap,
    );
  }

  FeatureResult? _projectDaySchedule({
    required DateTime campusNow,
    required DateTime targetDate,
    required List<WeekPresentation> weeks,
    required WeekPresentation? targetWeek,
  }) {
    final imported = _store.importedSchedule.value;
    if (imported.data case final hubWeeks? when hubWeeks.isNotEmpty) {
      final day = DateTime(targetDate.year, targetDate.month, targetDate.day);
      for (final (index, week) in hubWeeks.indexed) {
        final start = homeParseDate(week.startDate);
        final end = homeParseDate(week.endDate);
        if (start != null &&
            end != null &&
            !day.isBefore(start) &&
            !day.isAfter(end)) {
          final weekMeta =
              targetWeek ??
              WeekPresentation(
                number: index + 1,
                startDate: week.startDate,
                endDate: week.endDate,
                current: false,
                requestTerm: '',
                responseTerm: '',
              );
          final weekly = FeatureResult.success(
            details: week.slots,
            evidence: DataEvidence(
              accountId: _session.localAccountId ?? '',
              origin: DataOrigin.persisted,
              fetchedAt: imported.updatedAt ?? campusNow,
              complete: true,
              savedForOffline: true,
            ),
          );
          return homeProjectScheduleDay(weekly, weekMeta, targetDate);
        }
      }
    }
    final weeklySlot = _store.scheduleWeek.value;
    final weeklyFetchedAt =
        weeklySlot.data?.evidence?.fetchedAt ?? weeklySlot.updatedAt;
    final cachedWeek = homeWeekOn(
      weeks,
      weeklyFetchedAt != null ? homeCampusTime(weeklyFetchedAt) : campusNow,
    );
    if (targetWeek != null &&
        cachedWeek != null &&
        cachedWeek.number == targetWeek.number &&
        weeklySlot.data != null) {
      return homeProjectScheduleDay(weeklySlot.data!, targetWeek, targetDate);
    }
    return null;
  }

  FeatureSnapshot _todaySnapshot(
    String today,
    DateTime campusNow,
    List<WeekPresentation> weeks,
  ) {
    final slot = _store.scheduleToday.value;
    final scopeDate = slot.data?.evidence?.scopeDate;
    final isCrossDay = slot.hasData && scopeDate != null && scopeDate != today;
    if (!slot.hasData || isCrossDay) {
      final todayDate = DateTime(
        campusNow.year,
        campusNow.month,
        campusNow.day,
      );
      final projected = _projectDaySchedule(
        campusNow: campusNow,
        targetDate: todayDate,
        weeks: weeks,
        targetWeek: homeWeekOn(weeks, todayDate),
      );
      if (projected != null && projected.error == null) {
        return slotToFeatureSnapshot(
          FeatureId.schedule,
          SlotState<FeatureResult>(
            data: projected,
            activity: slot.activity,
            updatedAt:
                projected.evidence?.fetchedAt ??
                _store.importedSchedule.value.updatedAt ??
                _store.scheduleWeek.value.updatedAt,
            stale: true,
            issue: slot.issue,
          ),
        );
      }
      if (isCrossDay) {
        return slotToFeatureSnapshot(
          FeatureId.schedule,
          SlotState<FeatureResult>(activity: slot.activity, issue: slot.issue),
        );
      }
    }
    return slotToFeatureSnapshot(FeatureId.schedule, slot);
  }

  UiError? _sourceFailure(List<SlotState<dynamic>> sources) {
    for (final source in sources) {
      final data = source.data;
      final dataError = switch (data) {
        ReadMetadata(:final partialError) => partialError,
        FeatureResult(:final error) => error,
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
      ..._featureActivities(),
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

  Future<void> refresh() => Future.wait([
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
    final todaySnap = _todaySnapshot(today, campusNow, _scheduleWeeks());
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

    for (final detail in todaySnap.details) {
      final p = detail.presentation;
      if (p is TodayCoursePresentation) {
        final period = homeCoursePeriod(p.time, campusNow);
        if (period != null) {
          consider(period.start);
          consider(period.end);
        }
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
