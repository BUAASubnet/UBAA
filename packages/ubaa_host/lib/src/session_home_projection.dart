import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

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
  Timer? _midnight;
  String? _visibleDate;
  bool _visible = false;
  bool _cacheCleared = false;
  final AppSession _session;
  final DateTime Function() _now;
  final Iterable<SyncActivity> Function() _featureActivities;
  ResourceStore get _store => _session.store;
  late final ComputedListenable<HomeState> homeState;
  late final ComputedListenable<SyncActivity> homeActivity;

  void _init(List<Listenable> features) {
    final deps = <Listenable>[
      _dateRevision,
      _store.scheduleToday,
      _store.scheduleWeeks,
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
    final scheduleSnap = _todaySnapshot(today);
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
    final todoSources = [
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
      schedule: HomeScheduleState(date: today, snapshot: scheduleSnap),
      week: _store.scheduleWeeks.value.data,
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

  FeatureSnapshot _todaySnapshot(String today) {
    final slot = _store.scheduleToday.value;
    final scopeDate = slot.data?.evidence?.scopeDate;
    if (slot.hasData && scopeDate != null && scopeDate != today) {
      return slotToFeatureSnapshot(
        FeatureId.schedule,
        SlotState<FeatureResult>(activity: slot.activity, issue: slot.issue),
      );
    }
    return slotToFeatureSnapshot(FeatureId.schedule, slot);
  }

  UiError? _sourceFailure(List<SlotState<FeatureResult>> sources) {
    for (final source in sources) {
      final issue = source.issue ?? source.data?.error;
      if (issue != null) return issue;
      if (source.data?.evidence?.complete == false) {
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

  void onVisibilityChanged(bool visible) {
    _visible = visible;
    _store.setHomeVisible(visible);
    _midnight?.cancel();
    if (!visible) return;
    if (_cacheCleared) {
      _cacheCleared = false;
      unawaited(refresh());
      _scheduleMidnight();
    } else {
      onForegroundResumed();
    }
  }

  void onForegroundResumed() {
    if (!_visible) return;
    final today = homeDateKey(homeCampusTime(_now()));
    final state = _store.scheduleToday.value;
    final dayChanged = _visibleDate != null && _visibleDate != today;
    _visibleDate = today;
    _dateRevision.value++;
    final scopeDate = state.data?.evidence?.scopeDate;
    if (!_session.offline.value &&
        (dayChanged ||
            (state.hasData && scopeDate != null && scopeDate != today))) {
      unawaited(
        _store.refreshCoreSlot(
          CoreSlotId.scheduleToday,
          userInitiated: false,
          forceRefresh: true,
          supersedeInFlight: true,
        ),
      );
    }
    _scheduleMidnight();
  }

  void _scheduleMidnight() {
    _midnight?.cancel();
    final now = _now().toUtc().add(const Duration(hours: 8));
    final midnight = DateTime.utc(now.year, now.month, now.day + 1);
    _midnight = Timer(midnight.difference(now), onForegroundResumed);
  }

  void resetVisibility() {
    onVisibilityChanged(false);
    _visibleDate = null;
    _cacheCleared = false;
  }

  void dispose() {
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
