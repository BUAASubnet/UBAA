import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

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
      activeTarget = landingCoreId;

  final FeatureId feature;
  final ResourceSlot<FeatureResult> landingSlot;
  final CoreSlotId? landingCoreId;
  final ValueNotifier<FeatureSnapshot> notifier;
  ResourceSlot<FeatureResult> activeSlot;
  FeatureTarget? activeTarget;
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

  static const Set<FeatureId> _typedFeatures = <FeatureId>{
    FeatureId.classroom,
    FeatureId.evaluation,
    FeatureId.libbook,
  };

  void _initFeatures() {
    for (final feature in FeatureId.values) {
      final isTyped = _typedFeatures.contains(feature);
      final coreId = isTyped ? null : _targets.landing(feature);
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
            (binding.activeTarget is DynamicResourceKey &&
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
            binding.activeTarget is YgdkRecordsKey &&
            base.overview is! YgdkOverview
        ? _mergeYgdkOverviewSnapshot(
            base,
            binding.activeTarget! as YgdkRecordsKey,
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
    if (binding.activeTarget case final DynamicResourceKey key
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
      _store
          .dynamicSlot<ReadResult<LibraryLoans>>(key)
          .setPinnedVisible(visible);
    }
  }

  void onBackgrounded() => _home.onBackgrounded();

  void onForegroundResumed() => _home.onForegroundResumed();

  /// 离开功能页后保留查询与快照，释放可见引用。
  void onExitFeature(FeatureId feature) {
    final binding = _features[feature];
    if (_disposed || binding == null) return;
    binding.visible = false;
    binding.releaseVisibility?.call();
    binding.releaseVisibility = null;
    if (binding.activeTarget is DynamicResourceKey)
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
    final target = _targets.resolve(feature, query);
    final slot = switch (target) {
      DynamicResourceKey() => _store.dynamicSlot<FeatureResult>(target),
      CoreSlotId() => _store.coreSlot(target) as ResourceSlot<FeatureResult>,
    };
    // 对 SQLite 支撑的动态槽位（如按周课表），先在本地毫秒级回填再发布初始快照，
    // 避免切换周次时先闪一帧空 idle/LoadingPlaceholder。
    if (target is DynamicResourceKey &&
        target.backing == ResourceBacking.sqliteBacked &&
        !slot.value.hasData &&
        !query.fullRefresh) {
      await _store.hydrateDynamicIfEmpty<FeatureResult>(target);
      if (_disposed) return;
    }
    _bindFeatureSlot(
      binding,
      slot,
      dynamicKey: target is DynamicResourceKey ? target : null,
    );
    binding.activeTarget = target;
    if (recordQuery) binding.activeQuery = query;
    binding.requestRevision++;
    binding.notifier.value = _projectBindingSnapshot(feature, binding);
    if (target is DynamicResourceKey) {
      final isBykcKey = target is BykcKey;
      final staleAfterWrite =
          isBykcKey &&
          (_bykcFetchedGenerations[target] ?? 0) < _bykcWriteGeneration;
      if (isBykcKey) {
        _bykcFetchedGenerations[target] = _bykcWriteGeneration;
      }
      if (feature == FeatureId.ygdk &&
          target is YgdkRecordsKey &&
          (_store.ygdk.value.data == null || query.fullRefresh)) {
        await Future.wait<void>([
          _store.refreshCoreSlot(
            CoreSlotId.ygdk,
            userInitiated: query.fullRefresh,
            forceRefresh: query.fullRefresh,
          ),
          _store.refreshDynamicSlot<FeatureResult>(
            target,
            userInitiated: query.fullRefresh,
            forceRefresh: query.fullRefresh || staleAfterWrite,
          ),
        ]);
      } else {
        await _store.refreshDynamicSlot<FeatureResult>(
          target,
          userInitiated: query.fullRefresh,
          forceRefresh: query.fullRefresh || staleAfterWrite,
        );
      }
    } else if (target is CoreSlotId) {
      final staleAfterWrite =
          target == CoreSlotId.bykcChosen &&
          _bykcChosenFetchedGeneration < _bykcWriteGeneration;
      if (target == CoreSlotId.bykcChosen) {
        _bykcChosenFetchedGeneration = _bykcWriteGeneration;
      }
      await _store.refreshCoreSlot(
        target,
        userInitiated: query.fullRefresh,
        forceRefresh: query.fullRefresh || staleAfterWrite,
      );
    }
  }

  Future<void> onRetryFeature(FeatureId feature) async {
    if (_disposed) return;
    if (feature == FeatureId.evaluation) {
      await _store.refreshCoreSlot(
        CoreSlotId.evaluation,
        userInitiated: true,
        forceRefresh: true,
      );
      return;
    }
    final binding = _features[feature];
    if (binding == null) return;
    if (binding.activeTarget case final DynamicResourceKey key) {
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
    if (binding.activeTarget case final CoreSlotId coreId) {
      await _store.refreshCoreSlot(
        coreId,
        userInitiated: true,
        forceRefresh: true,
      );
      return;
    }
    await _runFeatureQuery(feature, const FeatureQuery(), recordQuery: false);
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
    _bykcFetchedGenerations.clear();
    for (final binding in _features.values) {
      if (binding.activeTarget case final DynamicResourceKey key) {
        if (!identical(binding.activeSlot, binding.landingSlot)) {
          _refreshReboundSlot(binding, key);
        } else if (key is CgyyDayKey) {
          binding.activeTarget = binding.landingCoreId;
          binding.activeQuery = null;
          binding.requestRevision++;
          binding.notifier.value = _projectBindingSnapshot(
            binding.feature,
            binding,
          );
        }
      }
    }
  }

  Future<ReadResult<LibraryLoans>> readLibraryLoans({
    bool forceRefresh = false,
  }) async {
    const key = LibraryLoansKey();
    await _store.refreshDynamicSlot<ReadResult<LibraryLoans>>(
      key,
      userInitiated: true,
      forceRefresh: forceRefresh,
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
