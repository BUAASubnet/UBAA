import 'dart:async';

import '../bridge/bridge_adapter.dart';
import 'dynamic_slot_registry.dart';
import 'home_todo_coordinator.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';

/// 核对 SQLite 水位，将本地记录回填到本会话的槽位并协调写后核对。
final class StorageWatermarkSync {
  StorageWatermarkSync(
    this._coreSlots,
    this._dynamicRegistry,
    this._homeTodos, {
    required ({BridgeSessionClient? client, int generation, bool disposed})
    Function()
    session,
    required DateTime Function() now,
    required void Function(CoreSlotId, Object) onCoreDataUpdated,
    required void Function() onExternalAgendaChanged,
    required void Function() rebuildCourseHubSnapshot,
    required Future<void> Function(
      CoreSlotId, {
      required bool userInitiated,
      required bool forceRefresh,
    })
    refreshCoreSlot,
    required Future<void> Function(
      DynamicResourceKey,
      ResourceSlot<dynamic>, {
      required bool userInitiated,
      required bool forceRefresh,
      bool supersedeInFlight,
    })
    loadDynamicSlot,
  }) : _session = session,
       _now = now,
       _onCoreDataUpdated = onCoreDataUpdated,
       _onExternalAgendaChanged = onExternalAgendaChanged,
       _rebuildCourseHubSnapshot = rebuildCourseHubSnapshot,
       _refreshCoreSlot = refreshCoreSlot,
       _loadDynamicSlot = loadDynamicSlot;

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots;
  final DynamicSlotRegistry _dynamicRegistry;
  final HomeTodoCoordinator _homeTodos;
  final ({BridgeSessionClient? client, int generation, bool disposed})
  Function()
  _session;
  final DateTime Function() _now;
  final void Function(CoreSlotId, Object) _onCoreDataUpdated;
  final void Function() _onExternalAgendaChanged;
  final void Function() _rebuildCourseHubSnapshot;
  final Future<void> Function(
    CoreSlotId, {
    required bool userInitiated,
    required bool forceRefresh,
  })
  _refreshCoreSlot;
  final Future<void> Function(
    DynamicResourceKey,
    ResourceSlot<dynamic>, {
    required bool userInitiated,
    required bool forceRefresh,
    bool supersedeInFlight,
  })
  _loadDynamicSlot;

  int _lastSeenCacheMutationSeq = 0;
  int _lastSeenAgendaFingerprint = 0;
  String? _scheduleImportScope;

  int get lastSeenMutationSeq => _lastSeenCacheMutationSeq;

  bool _isCurrent(int epoch) {
    final session = _session();
    return !session.disposed && session.generation == epoch;
  }

  void seedFromBootstrap(BootstrapData snapshot) {
    _lastSeenCacheMutationSeq = snapshot.mutationSeq;
    _lastSeenAgendaFingerprint = snapshot.agendaChangeFingerprint;
  }

  void recordMutationSeq(int seq) {
    if (seq > _lastSeenCacheMutationSeq) _lastSeenCacheMutationSeq = seq;
  }

  String? selectScheduleImportScope(String? scopeKey) {
    if (scopeKey != null) _scheduleImportScope = scopeKey;
    return _scheduleImportScope;
  }

  void reset() {
    _lastSeenCacheMutationSeq = 0;
    _lastSeenAgendaFingerprint = 0;
    _scheduleImportScope = null;
  }

  /// 前台恢复核对 SQLite `control.mutation_seq`；若 CLI 推进水位则立即重读本地仓储并标脏被删槽位。
  Future<bool> syncMutationSeq() async {
    final (:client, generation: epoch, :disposed) = _session();
    if (disposed || client == null) return false;
    final watermark = await client.checkStorageWatermark();
    if (!_isCurrent(epoch)) return false;
    final agendaChanged =
        watermark.agendaChangeFingerprint != _lastSeenAgendaFingerprint;
    final cacheChanged = watermark.cacheMutationSeq > _lastSeenCacheMutationSeq;
    if (agendaChanged) {
      _lastSeenAgendaFingerprint = watermark.agendaChangeFingerprint;
    }
    if (cacheChanged) {
      _lastSeenCacheMutationSeq = watermark.cacheMutationSeq;
      await _reloadBusinessWatermark(client, epoch);
    } else if (agendaChanged) {
      await _homeTodos.recomputeLocal();
    }
    if (!_isCurrent(epoch)) return false;
    if (agendaChanged) _onExternalAgendaChanged();
    return agendaChanged || cacheChanged;
  }

  Future<void> _reloadBusinessWatermark(
    BridgeSessionClient client,
    int epoch,
  ) async {
    await reloadSqliteBackedFromLocalCache(null, false, false, true);
    if (!_isCurrent(epoch)) return;
    final dynamicReloads = <Future<void>>[];
    for (final entry in _dynamicRegistry.entries.toList()) {
      if (entry.key.backing == ResourceBacking.sqliteBacked) {
        dynamicReloads.add(
          reloadOneDynamicLocalSlot(
            client,
            entry.key,
            entry.value,
            epoch,
            markStale: false,
            allowDuringInFlight: false,
            markStaleOnMissing: true,
          ),
        );
      } else {
        entry.value.markStale();
      }
    }
    if (dynamicReloads.isNotEmpty) {
      await Future.wait<void>(dynamicReloads);
    }
  }

  Future<void> reloadSqliteBackedFromLocalCache([
    Iterable<CoreSlotId>? targets,
    bool markStale = false,
    bool allowDuringInFlight = false,
    bool markStaleOnMissing = false,
    String? scopeKey,
  ]) async {
    final (:client, generation: epoch, :disposed) = _session();
    if (disposed || client == null) return;
    final requested = (targets ?? CoreSlotId.values).toList(growable: false);
    final baseIds = requested
        .where((id) => id != CoreSlotId.homeTodos && id != CoreSlotId.courseHub)
        .toList(growable: false);
    await Future.wait<void>([
      for (final id in baseIds)
        reloadOneLocalSlot(
          client,
          id,
          epoch,
          markStale: markStale,
          allowDuringInFlight: allowDuringInFlight,
          markStaleOnMissing: markStaleOnMissing,
          scopeKey: id == CoreSlotId.importedSchedule ? scopeKey : null,
        ),
    ]);
    if (!_isCurrent(epoch)) return;
    final shouldUpdateTodos =
        targets == null ||
        requested.contains(CoreSlotId.homeTodos) ||
        baseIds.any(kHomeTodoSourceSlots.contains);
    if (shouldUpdateTodos) {
      await _homeTodos.queueProjection(client, epoch);
      if (!_isCurrent(epoch)) return;
    }
    _rebuildCourseHubSnapshot();
  }

  Future<void> reloadOneLocalSlot(
    BridgeSessionClient client,
    CoreSlotId id,
    int epoch, {
    bool markStale = false,
    bool allowDuringInFlight = false,
    bool markStaleOnMissing = false,
    String? scopeKey,
  }) async {
    final slot = _coreSlots[id];
    if (slot == null ||
        slot.isDisposed ||
        epoch != _session().generation ||
        id.backing != ResourceBacking.sqliteBacked) {
      return;
    }
    final selectedScope = _scheduleImportScope;
    final isImport = id == CoreSlotId.importedSchedule;
    if (isImport &&
        scopeKey != null &&
        selectedScope != null &&
        scopeKey != selectedScope) {
      return;
    }
    try {
      final data = await client.readLocalCoreSlot(
        id,
        scopeKey: isImport ? scopeKey ?? selectedScope : null,
      );
      if (!_isCurrent(epoch) ||
          slot.isDisposed ||
          (isImport && selectedScope != _scheduleImportScope)) {
        return;
      }
      if (data == null) {
        if (markStaleOnMissing && slot.value.hasData) {
          slot.markStale();
        }
        return;
      }
      if (id == CoreSlotId.spocAssignments &&
          shouldRetainCompleteSpoc(slot.value.data, data)) {
        return;
      }
      final at =
          cachedCoreSlotTimestamp(data) ?? slot.value.updatedAt ?? _now();
      applyTypedCoreSlotData(
        id,
        slot,
        data,
        at,
        stale: markStale,
        allowDuringInFlight: allowDuringInFlight,
      );
      _onCoreDataUpdated(id, data);
    } on Object {
      // 本地重读异常不覆盖既有有效视图。
    }
  }

  Future<bool> reloadOneDynamicLocalSlot(
    BridgeSessionClient client,
    DynamicResourceKey key,
    ResourceSlot<dynamic> slot,
    int epoch, {
    required bool markStale,
    required bool allowDuringInFlight,
    required bool markStaleOnMissing,
  }) async {
    if (slot.isDisposed ||
        epoch != _session().generation ||
        key.backing != ResourceBacking.sqliteBacked) {
      return false;
    }
    try {
      final local = await client.readLocalDynamicSlot(key);
      if (!_isCurrent(epoch) || slot.isDisposed) {
        return false;
      }
      if (local == null) {
        if (markStaleOnMissing && slot.value.hasData) {
          slot.markStale();
        }
        return false;
      }
      applyTypedDynamicSlotData(
        slot,
        local,
        _now(),
        stale: markStale,
        allowDuringInFlight: allowDuringInFlight,
      );
      return true;
    } on Object {
      return false;
    }
  }

  /// 处理来自 Rust StreamSink 的 `ResourceUpdated` 推送事件。
  Future<void> onResourceUpdated(
    String resource, {
    required int mutationSeq,
    required bool batchFinal,
    String? scopeKey,
  }) async {
    final (:client, generation: epoch, :disposed) = _session();
    if (disposed || client == null) return;
    recordMutationSeq(mutationSeq);
    final affected = coreSlotsForResource(resource);
    await reloadSqliteBackedFromLocalCache(
      affected,
      !batchFinal,
      !batchFinal,
      batchFinal,
      scopeKey,
    );
    if (!_isCurrent(epoch)) return;
    // 关联动态槽位：SQLite 支撑槽优先本地重读（含渐进批次），绝不对扫描器资源回环触发在线重扫；
    // 仅写失效的可见非扫描槽位在终态时静默刷新一次。
    for (final entry in _dynamicRegistry.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource, scopeKey: scopeKey)) {
        continue;
      }
      final slot = entry.value;
      if (entry.key.backing == ResourceBacking.sqliteBacked) {
        final hydrated = await reloadOneDynamicLocalSlot(
          client,
          entry.key,
          slot,
          epoch,
          markStale: !batchFinal,
          allowDuringInFlight: !batchFinal,
          markStaleOnMissing: batchFinal,
        );
        if (!_isCurrent(epoch)) return;
        if (!hydrated &&
            batchFinal &&
            shouldOnlineRefreshDynamicOnEvent(entry.key, resource)) {
          if (slot.isVisible) {
            unawaited(
              _loadDynamicSlot(
                entry.key,
                slot,
                userInitiated: false,
                forceRefresh: true,
                supersedeInFlight: true,
              ),
            );
          } else {
            slot.markStale();
          }
        }
        continue;
      }
      if (!batchFinal ||
          !shouldOnlineRefreshDynamicOnEvent(entry.key, resource)) {
        continue;
      }
      if (slot.isVisible) {
        unawaited(
          _loadDynamicSlot(
            entry.key,
            slot,
            userInitiated: false,
            forceRefresh: true,
            supersedeInFlight: true,
          ),
        );
      } else {
        slot.markStale();
      }
    }
  }

  Future<void> hydrateDynamicIfEmpty(
    BridgeSessionClient client,
    DynamicResourceKey key,
    ResourceSlot<dynamic> slot,
    int epoch,
  ) async {
    try {
      final local = await client.readLocalDynamicSlot(key);
      if (!_isCurrent(epoch) || slot.isDisposed) return;
      if (local != null && !slot.value.hasData) {
        applyTypedDynamicSlotData(slot, local, _now());
      }
    } on Object {
      // 本地回填失败时继续在线拉取。
    }
  }

  /// 撤下受影响的旧操作，并只读核对学校结果。
  Future<void> reconcileAfterWrite(String resource, {int? mutationSeq}) async {
    if (mutationSeq != null) recordMutationSeq(mutationSeq);
    final reads = <Future<void>>[];
    for (final id in coreSlotsForResource(resource)) {
      if (id == CoreSlotId.homeTodos) continue;
      _coreSlots[id]!.reset();
      reads.add(_refreshCoreSlot(id, userInitiated: false, forceRefresh: true));
    }
    for (final entry in _dynamicRegistry.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource)) continue;
      final slot = entry.value;
      if (entry.key is LibraryLoansKey) {
        slot.markStale();
        continue;
      }
      slot.reset();
      if (slot.isVisible) {
        reads.add(
          _loadDynamicSlot(
            entry.key,
            slot,
            userInitiated: false,
            forceRefresh: true,
          ),
        );
      }
    }
    await Future.wait(reads);
  }
}
