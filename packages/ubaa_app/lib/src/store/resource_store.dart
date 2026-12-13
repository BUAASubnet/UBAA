import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show ValueListenable, VoidCallback;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show LocalDiagnostics;

import 'dynamic_slot_registry.dart';
import 'resource_diagnostics.dart';
import 'home_todo_coordinator.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';
import 'resource_store_slots.dart';
import 'storage_watermark_sync.dart';

export 'resource_store_helpers.dart' show HomeTodosReadiness;

/// 唯一客户端响应式资源镜像，管理 ~10 个核心常驻槽与引用计数动态槽位。
final class ResourceStore with CoreResourceSlots {
  ResourceStore({
    BridgeSessionClient? client,
    LocalDiagnostics? diagnostics,
    Duration dynamicEvictionDuration = const Duration(seconds: 60),
    DateTime Function()? now,
    this.onDynamicEvicted,
  }) : diagnostics = diagnostics ?? LocalDiagnostics(),
       _client = client,
       _now = now ?? clock.now {
    _dynamicRegistry = DynamicSlotRegistry(
      evictionDuration: dynamicEvictionDuration,
      now: _now,
      onEvicted: onDynamicEvicted,
    );
    for (final id in CoreSlotId.values) {
      _coreSlots[id] = createCoreResourceSlot(id)
        ..onFailure = resourceFailure(this.diagnostics, id);
    }
  }

  static const Duration defaultEvictionDuration = Duration(seconds: 60);

  final LocalDiagnostics diagnostics;
  BridgeSessionClient? _client;
  final DateTime Function() _now;
  final void Function(DynamicResourceKey key)? onDynamicEvicted;
  void Function(CoreSlotId id, Object data)? onCoreDataUpdated;
  Future<void> Function({required bool forceRefresh})? onLoadCourseHub;
  void Function(UiError error)? onUpdateRequired;
  VoidCallback? onBusinessCacheCleared;
  VoidCallback? onExternalAgendaChanged;
  AgendaService? get agendaService => _homeTodos.agendaService;
  set agendaService(AgendaService? service) =>
      _homeTodos.agendaService = service;

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots =
      <CoreSlotId, ResourceSlot<dynamic>>{};
  late final DynamicSlotRegistry _dynamicRegistry;
  late final _homeTodos = HomeTodoCoordinator(
    _coreSlots,
    now: _now,
    accountId: () => _accountId,
    accountScope: () => _accountScope,
    session: _currentSession,
    refreshCoreSlot: refreshCoreSlot,
  );
  late final _watermarkSync = StorageWatermarkSync(
    _coreSlots,
    _dynamicRegistry,
    _homeTodos,
    session: _currentSession,
    now: _now,
    onCoreDataUpdated: (id, data) => onCoreDataUpdated?.call(id, data),
    onExternalAgendaChanged: () => onExternalAgendaChanged?.call(),
    rebuildCourseHubSnapshot: rebuildCourseHubSnapshot,
    refreshCoreSlot: refreshCoreSlot,
    loadDynamicSlot: _loadDynamicEntry,
  );

  int _accountEpoch = 0;
  int _sessionGeneration = 0;
  String? _accountId;
  AccountScope _accountScope = AccountScope.initial;
  final CourseHubState courseHubState = CourseHubState();
  bool _disposed = false;

  int get lastSeenMutationSeq => _watermarkSync.lastSeenMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get sessionGeneration => _sessionGeneration;
  int get activeDynamicSlotCount => _dynamicRegistry.count;
  bool get isDisposed => _disposed;
  ValueListenable<HomeTodosReadiness> get homeTodosReadiness =>
      _homeTodos.readiness;
  BridgeSessionClient? get activeBridgeClient => _client;
  DateTime currentTimestamp() => _now();
  AccountScope get accountScopeSnapshot => _accountScope;
  set accountScopeSnapshot(AccountScope value) => setAccountScope(value);

  ({BridgeSessionClient? client, int generation, bool disposed})
  _currentSession() =>
      (client: _client, generation: _sessionGeneration, disposed: _disposed);

  void setAccountScope(AccountScope scope) {
    if (_disposed || scope == _accountScope) return;
    final unresolved = !homeAccountScopeResolved(_accountScope);
    final previous = filterSlotsForAccountScope(
      kHomeTodoSourceSlots,
      _accountScope,
    );
    _accountScope = scope;
    _homeTodos.invalidateInputs();
    _homeTodos.updateReadiness();
    rebuildCourseHubSnapshot();
    final applicable = filterSlotsForAccountScope(kHomeTodoSourceSlots, scope);
    final targets = applicable
        .where(
          (id) =>
              !previous.contains(id) ||
              (unresolved &&
                  homeAccountScopeResolved(scope) &&
                  !coreSlot(id).value.hasData),
        )
        .toList();
    if (targets.isNotEmpty) {
      unawaited(reloadSqliteBackedFromLocalCache(targets));
    } else if (homeTodos.value.hasData || _homeTodos.isHomeVisible) {
      unawaited(recomputeHomeTodosLocal());
    }
  }

  void setHomeVisible(bool visible) => _homeTodos.setHomeVisible(visible);
  bool? get effectiveGraduate => resolveCourseHubGraduate(
    scope: _accountScope,
    identity: portalIdentity.value.data,
    profile: campusProfile.value.data,
  );
  Future<void> reloadLocalCoreSlot(
    BridgeSessionClient client,
    CoreSlotId id,
    int epoch,
  ) => _watermarkSync.reloadOneLocalSlot(client, id, epoch);
  bool hasDynamicSlot(DynamicResourceKey key) => _dynamicRegistry.contains(key);

  void setYgdkReminderSettings(YgdkReminderSettings settings) =>
      _homeTodos.setReminderSettings(settings);

  @override
  ResourceSlot<dynamic> coreSlot(CoreSlotId id) => _coreSlots[id]!;

  /// 无订阅的槽位在宽限期结束后回收，仍新鲜的数据保留至自身时效结束。
  ResourceSlot<T> dynamicSlot<T>(DynamicResourceKey key) =>
      _dynamicRegistry.slot<T>(key)
        ..onFailure ??= resourceFailure(diagnostics, key);

  void attachClient(BridgeSessionClient? client, {String? accountId}) {
    _sessionGeneration++;
    _homeTodos.reset();
    _client = client;
    if (accountId != null) {
      _accountId = accountId;
    } else if (client == null) {
      _accountId = null;
    }
  }

  /// 在切入 `AppPhase.home` 前同步灌入冷启动快照（零网络、零骨架闪屏）。
  void seedFromBootstrap(BootstrapData snapshot) {
    if (_disposed) return;
    final at = snapshot.fetchedAt ?? _now();
    _watermarkSync.seedFromBootstrap(snapshot);
    _accountEpoch = snapshot.accountEpoch;
    if (snapshot.todaySchedule case final today?) {
      scheduleToday.seed(
        today,
        updatedAt: today.evidence?.fetchedAt ?? at,
        stale: true,
        preserveNewer: true,
      );
    }
    if (snapshot.weekSchedule case final week?) {
      scheduleWeek.seed(week, updatedAt: at, stale: true, preserveNewer: true);
    }
    _homeTodos.seedFromBootstrap(snapshot, at);
    if (snapshot.effectiveProfile case final profile?) {
      campusProfile.seed(
        profile,
        updatedAt: at,
        stale: true,
        preserveNewer: true,
      );
    }
    if (snapshot.campusProfile case final identity?) {
      portalIdentity.seed(
        identity,
        updatedAt: identity.fetchedAt,
        stale: true,
        preserveNewer: true,
      );
    }
  }

  /// 进入首页后先从本地 SQLite 回填缓存，再触发核心首页槽位静默重验（不转圈、不闪空）。
  Future<void> revalidateHomeOnStartup() async {
    if (_disposed || _client == null) return;
    final epoch = _sessionGeneration;
    final startup = filterSlotsForAccountScope(
      kHomeStartupSlots,
      _accountScope,
    );
    Future<void> loadSlot(CoreSlotId id, bool silent) => refreshCoreSlot(
      id,
      userInitiated: false,
      forceRefresh: false,
      preferSilentWhenEmpty:
          silent && (id == CoreSlotId.signinToday || id == CoreSlotId.ygdk),
    );
    final otherTasks = <Future<void>>[];
    await _homeTodos.trackHomeLoad((client, epoch) async {
      await reloadSqliteBackedFromLocalCache(kHomeLocalHydrationSlots, true);
      if (_disposed || epoch != _sessionGeneration) return;
      final silent = homeTodos.value.hasData || scheduleToday.value.hasData;
      final todoTasks = <Future<void>>[];
      for (final id in startup) {
        (kHomeTodoSourceSlots.contains(id) ? todoTasks : otherTasks).add(
          loadSlot(id, silent),
        );
      }
      await Future.wait<void>(todoTasks);
      if (_disposed || epoch != _sessionGeneration) return;
      await _homeTodos.queueProjection(client, epoch);
      if (!_disposed && epoch == _sessionGeneration) rebuildCourseHubSnapshot();
    });
    if (otherTasks.isNotEmpty) {
      await Future.wait<void>(otherTasks);
      if (!_disposed && epoch == _sessionGeneration) rebuildCourseHubSnapshot();
    }
  }

  /// 前台恢复或切 Tab 时仅重验可见且超过 `staleTime` 的已初始化槽位。
  Future<void> revalidateStaleVisible() async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    final current = _now();
    final visibleSources = {
      ...courseHubState.visibleSources(effectiveGraduate),
      if (_homeTodos.isHomeVisible) ...{
        CoreSlotId.scheduleToday,
        ...filterSlotsForAccountScope(kHomeTodoSourceSlots, _accountScope),
      },
    };
    final tasks = <Future<void>>[
      for (final entry in _coreSlots.entries)
        if (entry.key != CoreSlotId.courseHub &&
            shouldRevalidateSlot(
              entry.value,
              current,
              requiredByPage: visibleSources.contains(entry.key),
            ))
          refreshCoreSlot(entry.key, userInitiated: false, forceRefresh: false),
    ];
    for (final entry in _dynamicRegistry.entries.toList()) {
      final slot = entry.value;
      if (shouldRevalidateSlot(slot, current)) {
        tasks.add(
          _loadDynamicEntry(
            entry.key,
            slot,
            userInitiated: false,
            forceRefresh: false,
          ),
        );
      }
    }
    if (tasks.isNotEmpty) {
      await Future.wait<void>(tasks);
      if (_disposed || epoch != _sessionGeneration) return;
      rebuildCourseHubSnapshot();
    }
  }

  /// 前台恢复核对 SQLite `control.mutation_seq`；若 CLI 推进水位则立即重读本地仓储并标脏被删槽位。
  Future<bool> syncMutationSeq() => _watermarkSync.syncMutationSeq();

  Future<void> reloadSqliteBackedFromLocalCache([
    Iterable<CoreSlotId>? targets,
    bool markStale = false,
    bool allowDuringInFlight = false,
    bool markStaleOnMissing = false,
    String? scopeKey,
  ]) => _watermarkSync.reloadSqliteBackedFromLocalCache(
    targets,
    markStale,
    allowDuringInFlight,
    markStaleOnMissing,
    scopeKey,
  );

  /// 处理来自 Rust StreamSink 的 `ResourceUpdated` 推送事件。
  Future<void> onResourceUpdated(
    String resource, {
    required int mutationSeq,
    required bool batchFinal,
    String? scopeKey,
  }) => _watermarkSync.onResourceUpdated(
    resource,
    mutationSeq: mutationSeq,
    batchFinal: batchFinal,
    scopeKey: scopeKey,
  );

  Future<void> refreshCoreSlot(
    CoreSlotId id, {
    bool userInitiated = true,
    bool forceRefresh = true,
    bool preferSilentWhenEmpty = false,
    bool supersedeInFlight = false,
    String? scopeKey,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    if (id == CoreSlotId.courseHub) {
      await onLoadCourseHub?.call(forceRefresh: forceRefresh);
      return;
    }
    if (id == CoreSlotId.homeTodos) {
      await _homeTodos.refreshHomeTodos(
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (id == CoreSlotId.importedSchedule) {
      scopeKey = _watermarkSync.selectScheduleImportScope(scopeKey);
    }
    await _loadCoreSlot(
      id,
      client,
      userInitiated: userInitiated,
      forceRefresh: forceRefresh,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
      scopeKey: scopeKey,
      supersedeInFlight: supersedeInFlight,
    );
    if (_disposed || epoch != _sessionGeneration) return;
    if (kHomeTodoSourceSlots.contains(id) &&
        (homeTodos.value.hasData ||
            homeTodos.isVisible ||
            _homeTodos.isHomeVisible)) {
      await _homeTodos.queueProjection(client, epoch);
      if (_disposed || epoch != _sessionGeneration) return;
    }
    if (id == CoreSlotId.spocAssignments ||
        id == CoreSlotId.spocCourses ||
        id == CoreSlotId.judgeSummaries ||
        id == CoreSlotId.exams ||
        id == CoreSlotId.grades ||
        id == CoreSlotId.importedSchedule ||
        id == CoreSlotId.scheduleWeeks ||
        id == CoreSlotId.scheduleTerms ||
        id == CoreSlotId.portalIdentity ||
        id == CoreSlotId.campusProfile) {
      rebuildCourseHubSnapshot();
      if ((id == CoreSlotId.spocAssignments ||
              id == CoreSlotId.judgeSummaries) &&
          courseHubState.courseHubEntered &&
          agendaService != null) {
        unawaited(refreshCourseHubAssignmentOverrides(agendaService));
      }
    }
  }

  Future<void> refreshDynamicSlot<T>(
    DynamicResourceKey key, {
    bool userInitiated = false,
    bool forceRefresh = false,
  }) async {
    if (_disposed || _client == null) return;
    final slot = dynamicSlot<T>(key);
    await _loadDynamicEntry(
      key,
      slot,
      userInitiated: userInitiated,
      forceRefresh: forceRefresh,
    );
  }

  Future<void> _loadCoreSlot(
    CoreSlotId id,
    BridgeSessionClient client, {
    required bool userInitiated,
    required bool forceRefresh,
    bool preferSilentWhenEmpty = false,
    bool supersedeInFlight = false,
    String? scopeKey,
  }) async {
    final slot = _coreSlots[id]!;
    Future<void> loadTyped<T>() => (slot as ResourceSlot<T>).load(
      fetcher: (cancel) async {
        final read = await client.fetchCoreSlot(
          id,
          forceRefresh: forceRefresh,
          cancellation: cancel,
          scopeKey: scopeKey,
        );
        if (id == CoreSlotId.spocAssignments &&
            shouldRetainCompleteSpoc(slot.value.data, read)) {
          throw (read as FeatureResult).error!;
        }
        if (kHomeTodoSourceSlots.contains(id)) {
          keepCompleteOnUnobservedRead(slot.value.data, read);
        }
        return read as T?;
      },
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
    );

    await loadTypedResource(slot, loadTyped);
    if (_disposed) return;
    _reportSlotError(slot);
    final state = slot.value;
    if (state.data != null && state.issue == null) {
      onCoreDataUpdated?.call(id, state.data as Object);
    }
  }

  Future<void> _loadDynamicEntry(
    DynamicResourceKey key,
    ResourceSlot<dynamic> slot, {
    required bool userInitiated,
    required bool forceRefresh,
    bool supersedeInFlight = false,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    if (!forceRefresh &&
        !slot.value.hasData &&
        key.backing == ResourceBacking.sqliteBacked) {
      await _watermarkSync.hydrateDynamicIfEmpty(client, key, slot, epoch);
    }
    if (_disposed || epoch != _sessionGeneration || slot.isDisposed) return;
    Future<void> loadTyped<T>() => (slot as ResourceSlot<T>).load(
      fetcher: (cancel) async {
        final read = await client.fetchDynamicSlot(
          key,
          forceRefresh: forceRefresh,
          cancellation: cancel,
        );
        if (key is CgyyOrdersKey && !key.hangzhou) {
          keepCompleteOnUnobservedRead(slot.value.data, read);
        }
        return read as T?;
      },
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
    );

    await loadTypedResource(slot, loadTyped);
    if (!_disposed && epoch == _sessionGeneration) _reportSlotError(slot);
  }

  void _reportSlotError(ResourceSlot<dynamic> slot) {
    if (updateRequiredIssue(slot) case final issue?) {
      onUpdateRequired?.call(issue);
    }
  }

  /// 仅用当前客户端本地槽位与离线日程重算 `homeTodos`，零网络请求。
  /// 日程页和助手共用同一条本地刷新路径，不额外请求学校数据。
  void notifyAgendaChanged() {
    if (_disposed) return;
    unawaited(recomputeHomeTodosLocal());
    onExternalAgendaChanged?.call();
  }

  Future<void> recomputeHomeTodosLocal() => _homeTodos.recomputeLocal();

  /// 写操作完成后按资源域就地重刷活跃的动态槽位，并将保活中或由页面流控接管的槽位标脏。
  void invalidateDynamicMatching(String resource) {
    if (_disposed) return;
    for (final entry in _dynamicRegistry.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource)) continue;
      if (entry.value.isVisible && entry.key.autoRefreshOnEvent) {
        unawaited(
          _loadDynamicEntry(
            entry.key,
            entry.value,
            userInitiated: false,
            forceRefresh: true,
            supersedeInFlight: true,
          ),
        );
      } else {
        entry.value.cancelInFlight();
        entry.value.markStale();
      }
    }
  }

  Future<void> refreshCourseHubAssignmentOverrides(
    AgendaService? service,
  ) async {
    if (_disposed || service == null) return;
    final epoch = _sessionGeneration;
    try {
      final overrides = await readCourseHubAssignmentCompletionOverrides(
        agendaService: service,
        spocData: spocAssignments.value.data,
        judgeData: judgeSummaries.value.data,
        isCurrent: () => !_disposed && epoch == _sessionGeneration,
      );
      if (_disposed || epoch != _sessionGeneration || overrides == null) {
        return;
      }
      courseHubState.assignmentCompletionOverrides = overrides;
      rebuildCourseHubSnapshot();
    } on Object {
      // 日程服务尚未打开或暂时不可用时保留现有完成覆盖状态。
    }
  }

  void rebuildCourseHubSnapshot() {
    if (_disposed) return;
    final snapshot = buildCourseHubSnapshotFromSlots(
      _coreSlots,
      accountScope: _accountScope,
      state: courseHubState,
      now: _now(),
    );
    if (snapshot != null) {
      courseHub.seed(snapshot, updatedAt: _now(), stale: false);
    }
  }

  /// 清理可淘汰业务缓存槽位，保留持久化 `user_state`（如导入课表）。
  void clearBusinessSlots() {
    _sessionGeneration++;
    _homeTodos.reset(keepAgenda: true);
    _dynamicRegistry.clear();
    for (final entry in _coreSlots.entries) {
      if (entry.key == CoreSlotId.importedSchedule) continue;
      entry.value.reset();
    }
    rebuildCourseHubSnapshot();
    onBusinessCacheCleared?.call();
  }

  /// 清空全部槽位状态并取消所有动态槽位回收计时器（退出/切号零泄漏）。
  void resetAll() {
    _sessionGeneration++;
    _homeTodos.reset();
    _dynamicRegistry.clear();
    for (final slot in _coreSlots.values) {
      slot.reset();
    }
    _watermarkSync.reset();
    _accountEpoch = 0;
    _homeTodos.setReminderSettings(const YgdkReminderSettings());
    _accountScope = AccountScope.initial;
    courseHubState.reset();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionGeneration++;
    _client = null;
    _dynamicRegistry.dispose();
    for (final slot in _coreSlots.values) {
      slot.dispose();
    }
    _coreSlots.clear();
    _homeTodos.dispose();
  }
}

extension ResourceStoreWrites on ResourceStore {
  /// 撤下受影响的旧操作，并只读核对学校结果。
  Future<void> reconcileAfterWrite(String resource, {int? mutationSeq}) =>
      _watermarkSync.reconcileAfterWrite(resource, mutationSeq: mutationSeq);
}

/// 日程页与助手使用同一份当前学期判断。
extension AgendaTerm on ResourceStore {
  String get currentAgendaTerm {
    final weeks = scheduleWeeks.value.data?.details;
    if (weeks != null) {
      for (final detail in weeks) {
        final p = detail.presentation;
        if (p is WeekPresentation && p.responseTerm.trim().isNotEmpty) {
          return p.responseTerm.trim();
        }
        if (p is WeekPresentation && p.requestTerm.trim().isNotEmpty) {
          return p.requestTerm.trim();
        }
      }
    }
    final terms = scheduleTerms.value.data?.details;
    if (terms != null) {
      for (final detail in terms) {
        final p = detail.presentation;
        if (p is TermPresentation && p.selected && p.code.trim().isNotEmpty) {
          return p.code.trim();
        }
      }
    }
    return '';
  }
}
