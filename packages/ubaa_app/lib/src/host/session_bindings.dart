import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

import 'agenda_schedule_refresh.dart';
import 'session_bindings_campus.dart';
import 'session_home_projection.dart';

/// 将 [AppSession] 与 [ResourceStore] 投影为各标签页/卡片独立消费的局部 [ValueListenable]。
final class HostSessionBindings {
  HostSessionBindings({required AppSession session, DateTime Function()? now})
    : _session = session,
      _now = now ?? DateTime.now {
    _initCourseHub();
    _initCampus();
    _home = SessionHomeProjection(_session, _now);
    _store.onBusinessCacheCleared = _onBusinessCacheCleared;
    _store.onExternalAgendaChanged = _refreshAgendaProjection;
  }

  final AppSession _session;
  final DateTime Function() _now;
  bool _disposed = false;

  late final SessionHomeProjection _home;
  ComputedListenable<HomeState> get homeState => _home.homeState;
  ComputedListenable<SyncActivity> get homeActivity => _home.homeActivity;
  late final ComputedListenable<CourseHubSnapshot> courseHub;
  late final ComputedListenable<CampusAccountOverview> campusOverview;
  late final CampusAccountService campusAccountService;
  final ValueNotifier<int> agendaRevision = ValueNotifier<int>(0);
  int businessCacheEpoch = 0;
  AgendaService? get _agendaService => _store.agendaService;
  late final _auth = _session.current;
  late final _store = _auth.store;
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
      compute: () => computeCampusOverview(_store, _now),
    );
    campusAccountService = StoreCampusAccountService(_session, _now);
  }

  void onHomeVisibilityChanged(bool visible) =>
      _home.onVisibilityChanged(visible);

  void onCampusVisibilityChanged(bool visible) {
    if (_disposed) return;
    for (final slot in [
      _store.campusProfile,
      _store.portalIdentity,
      _store.campusMetrics,
      _store.networkUsage,
    ]) {
      slot.setPinnedVisible(visible);
    }
  }

  void onLoansVisibilityChanged(bool visible) {
    if (_disposed) return;
    const key = LibraryLoansKey();
    if (visible || _store.hasDynamicSlot(key)) {
      _store
          .dynamicSlot<ReadResult<LibraryLoans>>(key)
          .setPinnedVisible(visible);
    }
  }

  void onBackgrounded() => _home.onBackgrounded();

  void onForegroundResumed() => _home.onForegroundResumed();

  Future<void> refreshHome() => _home.refresh();

  Future<void> refreshHomeSource(FeatureId feature) async {
    if (_disposed) return;
    final coreId = homeCoreSlots[feature];
    if (coreId != null) {
      await _store.refreshCoreSlot(
        coreId,
        userInitiated: true,
        forceRefresh: true,
      );
    }
  }

  Future<void> refreshCourseHub() {
    if (_disposed) return Future<void>.value();
    return _store.ensureCourseHubLoaded(
      agendaService: _agendaService,
      forceRefresh: true,
    );
  }

  void onNeedCourseHub() {
    if (_disposed) return;
    unawaited(_store.ensureCourseHubLoaded(agendaService: _agendaService));
  }

  void onEnterCourseHub() {
    _store.setCourseHubVisible(true);
    onNeedCourseHub();
  }

  void onLeaveCourseHub() => _store.setCourseHubVisible(false);

  Future<void> setCourseHubJudgeLink(
    String courseKey,
    String judgeCourseId,
    bool linked,
  ) => _auth.trackWrite(
    _store.setCourseHubJudgeLink(courseKey, judgeCourseId, linked),
  );

  void onAgendaStoreOpened(AgendaService? service, {AgendaFailure? failure}) {
    if (_disposed) return;
    _store.setAgendaService(service, failure: failure);
    agendaRevision.value++;
    unawaited(_store.recomputeHomeTodosLocal());
    if (service != null) {
      unawaited(_store.refreshCourseHubLocalTodos(service));
    }
  }

  void notifyAgendaChanged() {
    if (_disposed) return;
    _store.notifyAgendaChanged();
  }

  void _refreshAgendaProjection() {
    agendaRevision.value++;
    unawaited(_store.refreshCourseHubLocalTodos(_agendaService));
  }

  Future<bool> recoverAuthForAgendaSync() => _auth.isActive
      ? _session.recoverAuthForAgendaSync()
      : Future.value(false);

  Future<void> ensureAgendaSchedule() async {
    if (_disposed) return;
    final tasks = refreshMissingAgendaSchedule(_store, _now());
    if (tasks.isEmpty) return;
    await Future.wait<void>(tasks);
    if (!_disposed) agendaRevision.value++;
  }

  void _onBusinessCacheCleared() {
    if (_disposed) return;
    businessCacheEpoch++;
    _home.onCacheCleared();
    agendaRevision.value++;
  }

  Future<ReadResult<LibraryLoans>> readLibraryLoans({
    bool forceRefresh = false,
  }) async {
    const key = LibraryLoansKey();
    await _store.refreshDynamicSlot<ReadResult<LibraryLoans>>(
      key,
      userInitiated: true,
      forceRefresh: forceRefresh,
      supersedeInFlight: forceRefresh,
    );
    final slot = _store.dynamicSlot<ReadResult<LibraryLoans>>(key).value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ??
        const ReadResult<LibraryLoans>(
          data: LibraryLoans(entries: <LibraryLoan>[], total: 0),
        );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _store.onBusinessCacheCleared = null;
    _store.onExternalAgendaChanged = null;
    _home.dispose();
    agendaRevision.dispose();
    courseHub.dispose();
    campusOverview.dispose();
  }
}
