import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart' show ShellCourseHubInputs;

import 'agenda_schedule_refresh.dart';
import 'session_bindings_campus.dart';
import 'session_home_projection.dart';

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
  VoidCallback? releaseVisibility;
  bool visible = false;
  VoidCallback? ygdkOverviewListener;
}

/// 将 [AppSession] 与 [ResourceStore] 投影为各标签页/卡片独立消费的局部 [ValueListenable]。
final class HostSessionBindings {
  HostSessionBindings({required AppSession session, DateTime Function()? now})
    : _session = session,
      _now = now ?? DateTime.now {
    _initCourseHub();
    _initCampus();
    _initFeatures();
    _home = SessionHomeProjection(
      _session,
      _now,
      [...snapshotListenables.values],
      () => _features.values
          .map((binding) => binding.activeSlot.value.activity)
          .where((activity) => activity == SyncActivity.userRefreshing),
    );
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
  final Map<FeatureId, ValueNotifier<FeatureSnapshot>> snapshotListenables = {};
  final Map<FeatureId, _FeatureBinding> _features = {};
  int _bykcWriteGeneration = 0;
  int _bykcChosenFetchedGeneration = 0;
  final Map<DynamicResourceKey, int> _bykcFetchedGenerations = {};

  void markBykcDynamicInvalidated() {
    _bykcWriteGeneration++;
  }

  late final _auth = _session.current;
  late final _store = _auth.store;
  late final _targets = FeatureTargets(_store, _now);

  Map<FeatureId, FeatureSnapshot> get initialSnapshots => {
    for (final entry in snapshotListenables.entries)
      entry.key: entry.value.value,
  };

  void _initCourseHub() {
    courseHub = ComputedListenable<CourseHubSnapshot>(
      dependencies: [_store.courseHub],
      compute: () =>
          _store.courseHub.value.data ?? const CourseHubSnapshot(sources: {}),
      equals: courseHubSameContent,
    );
  }

  ShellCourseHubInputs get shellCourseHub => ShellCourseHubInputs(
    courseHub: courseHub,
    onEnterCourseHub: onEnterCourseHub,
    onNeedCourseHub: onNeedCourseHub,
    onLeaveCourseHub: onLeaveCourseHub,
    onRefreshCourseHub: refreshCourseHub,
    onSetJudgeLink: setCourseHubJudgeLink,
  );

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

  void _initFeatures() {
    for (final feature in FeatureId.values) {
      final coreId = _targets.landing(feature);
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
        if (_disposed ||
            (binding.activeDynamicKey != null &&
                identical(binding.activeSlot, binding.landingSlot)))
          return;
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

  Future<void> onFeatureQuery(FeatureId feature, FeatureQuery query) =>
      _runFeatureQuery(feature, query, recordQuery: true);

  void onEnterFeature(FeatureId feature) {
    final binding = _features[feature];
    if (_disposed || binding == null || binding.visible) return;
    binding.visible = true;
    if (binding.activeDynamicKey case final key?
        when identical(binding.activeSlot, binding.landingSlot)) {
      _refreshReboundSlot(binding, key);
    } else {
      binding.releaseVisibility = binding.activeSlot.retainVisibility();
    }
  }

  void _refreshReboundSlot(_FeatureBinding binding, DynamicResourceKey key) {
    _bindFeatureSlot(
      binding,
      _store.dynamicSlot<FeatureResult>(key),
      dynamicKey: key,
    );
    binding.requestRevision++;
    binding.listener!();
    unawaited(_store.refreshDynamicSlot<FeatureResult>(key));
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
      _store.dynamicSlot<List<LibraryLoan>>(key).setPinnedVisible(visible);
    }
  }

  void onForegroundResumed() => _home.onForegroundResumed();

  /// 离开功能页后保留查询与快照，释放可见引用。
  void onExitFeature(FeatureId feature) {
    final binding = _features[feature];
    if (_disposed || binding == null) return;
    binding.visible = false;
    binding.releaseVisibility?.call();
    binding.releaseVisibility = null;
    if (binding.activeDynamicKey != null)
      _bindFeatureSlot(binding, binding.landingSlot);
  }

  void _bindFeatureSlot(
    _FeatureBinding binding,
    ResourceSlot<FeatureResult> slot, {
    DynamicResourceKey? dynamicKey,
  }) {
    if (!identical(binding.activeSlot, slot)) {
      binding.releaseVisibility?.call();
      binding.releaseVisibility = binding.visible
          ? slot.retainVisibility()
          : null;
      binding.activeSlot.removeListener(binding.listener!);
      binding.activeSlot = slot;
      slot.addListener(binding.listener!);
    }
    if (dynamicKey is YgdkRecordsKey) {
      if (binding.ygdkOverviewListener == null) {
        binding.ygdkOverviewListener = binding.listener;
        _store.ygdk.addListener(binding.listener!);
      }
    } else if (binding.ygdkOverviewListener case final listener?) {
      _store.ygdk.removeListener(listener);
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
    final (coreId, dynamicKey) = _targets.resolve(feature, query);
    final nextSlot = dynamicKey != null
        ? _store.dynamicSlot<FeatureResult>(dynamicKey)
        : (coreId != null
              ? _store.coreSlot(coreId) as ResourceSlot<FeatureResult>
              : binding.activeSlot);
    _bindFeatureSlot(binding, nextSlot, dynamicKey: dynamicKey);
    binding.activeCoreId = dynamicKey == null ? coreId : null;
    binding.activeDynamicKey = dynamicKey;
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

  Future<void> onRetryFeature(FeatureId feature) async {
    if (_disposed) return;
    final binding = _features[feature];
    if (binding == null) return;
    if (binding.activeDynamicKey case final key?) {
      _bindFeatureSlot(
        binding,
        _store.dynamicSlot<FeatureResult>(key),
        dynamicKey: key,
      );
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

  void onAgendaStoreOpened(AgendaService? service) {
    if (_disposed) return;
    _store.agendaService = service;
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
    _bykcFetchedGenerations.clear();
    for (final binding in _features.values) {
      if (binding.activeDynamicKey case final key?
          when !identical(binding.activeSlot, binding.landingSlot)) {
        _refreshReboundSlot(binding, key);
      }
    }
  }

  Future<List<LibraryLoan>> readLibraryLoans({
    bool forceRefresh = false,
  }) async {
    const key = LibraryLoansKey();
    await _store.refreshDynamicSlot<List<LibraryLoan>>(
      key,
      userInitiated: true,
      forceRefresh: forceRefresh,
    );
    final slot = _store.dynamicSlot<List<LibraryLoan>>(key).value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const <LibraryLoan>[];
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _store.onBusinessCacheCleared = null;
    _store.onExternalAgendaChanged = null;
    _home.dispose();
    for (final binding in _features.values) {
      binding.releaseVisibility?.call();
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
    courseHub.dispose();
    campusOverview.dispose();
  }
}
