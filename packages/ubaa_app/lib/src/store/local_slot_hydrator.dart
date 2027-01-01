import 'dart:async';

import 'package:ubaa_app/domain.dart'
    show LibBookBookingsPage, ReadMetadata, ReadResult;
import 'package:ubaa_app/telemetry.dart' show TelemetryOutcome;

import '../bridge/bridge_adapter.dart';
import '../host/coordinators/telemetry_recorder.dart';
import 'dynamic_slot_registry.dart';
import 'home_todo_coordinator.dart';
import 'resource_diagnostics.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';

// 渐进批次尚未覆盖全部数据，等终态批次再展示部分失败。
Object _batchData(Object data, bool allowDuringInFlight) =>
    allowDuringInFlight &&
        data is ReadMetadata &&
        data.partialError != null &&
        data.evidence?.complete == false
    ? data.withPartialError(null)
    : data;

/// 将本机 SQLite 缓存记录回填到当前会话槽位，并协调写后核对。
final class LocalSlotHydrator {
  LocalSlotHydrator(
    this._coreSlots,
    this._dynamicRegistry,
    this._homeTodos, {
    required ({BridgeSessionClient? client, int generation, bool disposed})
    Function()
    session,
    required DateTime Function() now,
    required void Function(CoreSlotId, Object) onCoreDataUpdated,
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
    this.telemetry,
  }) : _session = session,
       _now = now,
       _onCoreDataUpdated = onCoreDataUpdated,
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
  final HostTelemetryRecorder? telemetry;

  void _recordCacheRead(Object key, ResourceSlot<dynamic> slot, Object? data) {
    final recorder = telemetry;
    if (recorder == null) return;
    final stale =
        data != null &&
        slot.isCandidateStale(data, _now(), cachedCoreSlotTimestamp(data));
    recorder.cacheRead(
      resourceFeature(key),
      result: HostTelemetryRecorder.classifyCacheRead(data, stale: stale),
    );
  }

  void _recordCacheFailure(Object key) {
    telemetry?.cacheRead(
      resourceFeature(key),
      result: TelemetryOutcome.failure,
    );
  }

  int _lastSeenCacheMutationSeq = 0;
  String? _scheduleImportScope;

  int get lastSeenMutationSeq => _lastSeenCacheMutationSeq;

  bool _isCurrent(int epoch) {
    final session = _session();
    return !session.disposed && session.generation == epoch;
  }

  void seedFromBootstrap(BootstrapData snapshot) {
    _lastSeenCacheMutationSeq = snapshot.mutationSeq;
  }

  void recordMutationSeq(int seq) {
    if (seq > _lastSeenCacheMutationSeq) _lastSeenCacheMutationSeq = seq;
  }

  String? selectScheduleImportScope(String? scopeKey) {
    if (scopeKey != null) _scheduleImportScope = scopeKey;
    return _scheduleImportScope;
  }

  /// 进程内助手变更学校缓存后，重读 SQLite 支撑槽位并将动态槽位标脏或回填。
  Future<void> reloadAllLocalAndMarkDynamicStale() async {
    final (:client, generation: epoch, :disposed) = _session();
    if (disposed || client == null) return;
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
    final touchesTodoSources =
        targets == null ||
        requested.contains(CoreSlotId.homeTodos) ||
        baseIds.any(kHomeTodoSourceSlots.contains);
    if (touchesTodoSources) _homeTodos.beginLocalHydration();
    var anyTodoSourceChanged = false;
    try {
      // 并行读完本批本地 SQLite 槽位后再在单次同步循环内统一提交，
      // 避免前半批槽位先落地而触发残缺待办投影覆盖引导快照。
      final reads =
          await Future.wait<
            ({CoreSlotId id, Object? data, String? selectedScope, bool skipped})
          >([
            for (final id in baseIds)
              _readOneLocalSlot(
                client,
                id,
                epoch,
                scopeKey: id == CoreSlotId.importedSchedule ? scopeKey : null,
              ),
          ]);
      if (!_isCurrent(epoch)) return;
      for (final read in reads) {
        if (read.skipped) continue;
        final changed = _commitOneLocalSlot(
          read.id,
          read.data,
          epoch,
          selectedScope: read.selectedScope,
          markStale: markStale,
          allowDuringInFlight: allowDuringInFlight,
          markStaleOnMissing: markStaleOnMissing,
        );
        if (changed && kHomeTodoSourceSlots.contains(read.id)) {
          anyTodoSourceChanged = true;
        }
      }
    } finally {
      if (touchesTodoSources) _homeTodos.endLocalHydration();
    }
    if (!_isCurrent(epoch)) return;
    final shouldUpdateTodos =
        requested.contains(CoreSlotId.homeTodos) || anyTodoSourceChanged;
    if (shouldUpdateTodos) {
      await _homeTodos.queueProjection(client, epoch);
      if (!_isCurrent(epoch)) return;
    }
    _rebuildCourseHubSnapshot();
  }

  Future<({CoreSlotId id, Object? data, String? selectedScope, bool skipped})>
  _readOneLocalSlot(
    BridgeSessionClient client,
    CoreSlotId id,
    int epoch, {
    String? scopeKey,
  }) async {
    final slot = _coreSlots[id];
    if (slot == null ||
        slot.isDisposed ||
        epoch != _session().generation ||
        id.backing != ResourceBacking.sqliteBacked) {
      return (id: id, data: null, selectedScope: null, skipped: true);
    }
    final selectedScope = _scheduleImportScope;
    final isImport = id == CoreSlotId.importedSchedule;
    if (isImport &&
        scopeKey != null &&
        selectedScope != null &&
        scopeKey != selectedScope) {
      return (id: id, data: null, selectedScope: selectedScope, skipped: true);
    }
    try {
      final data = await client.readLocalCoreSlot(
        id,
        scopeKey: isImport ? scopeKey ?? selectedScope : null,
      );
      if (_isCurrent(epoch) && !slot.isDisposed) {
        _recordCacheRead(id, slot, data);
      }
      return (id: id, data: data, selectedScope: selectedScope, skipped: false);
    } on Object {
      if (_isCurrent(epoch) && !slot.isDisposed) {
        _recordCacheFailure(id);
      }
      // 本地重读异常不覆盖既有有效视图。
      return (id: id, data: null, selectedScope: selectedScope, skipped: true);
    }
  }

  bool _commitOneLocalSlot(
    CoreSlotId id,
    Object? data,
    int epoch, {
    String? selectedScope,
    bool markStale = false,
    bool allowDuringInFlight = false,
    bool markStaleOnMissing = false,
  }) {
    final slot = _coreSlots[id];
    final isImport = id == CoreSlotId.importedSchedule;
    if (slot == null ||
        !_isCurrent(epoch) ||
        slot.isDisposed ||
        (isImport && selectedScope != _scheduleImportScope)) {
      return false;
    }
    if (data == null) {
      if (markStaleOnMissing && slot.value.hasData) {
        slot.markStale();
        return true;
      }
      return false;
    }
    if (id == CoreSlotId.spocAssignments &&
        shouldRetainCompleteSpoc(slot.value.data, data)) {
      return false;
    }
    final effectiveData = _batchData(data, allowDuringInFlight);
    final at =
        cachedCoreSlotTimestamp(effectiveData) ??
        slot.value.updatedAt ??
        _now();
    slot.seedUntyped(
      effectiveData,
      fallbackUpdatedAt: at,
      stale: markStale,
      allowDuringInFlight: allowDuringInFlight,
    );
    _onCoreDataUpdated(id, effectiveData);
    return true;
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
    final read = await _readOneLocalSlot(client, id, epoch, scopeKey: scopeKey);
    if (read.skipped) return;
    _commitOneLocalSlot(
      read.id,
      read.data,
      epoch,
      selectedScope: read.selectedScope,
      markStale: markStale,
      allowDuringInFlight: allowDuringInFlight,
      markStaleOnMissing: markStaleOnMissing,
    );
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
      _recordCacheRead(key, slot, local);
      if (local == null) {
        if (markStaleOnMissing && slot.value.hasData) {
          slot.markStale();
        }
        return false;
      }
      slot.seedUntyped(
        _batchData(local, allowDuringInFlight),
        fallbackUpdatedAt: _now(),
        useEvidenceTimestamp: true,
        stale: markStale,
        allowDuringInFlight: allowDuringInFlight,
      );
      return true;
    } on Object {
      if (_isCurrent(epoch) && !slot.isDisposed) {
        _recordCacheFailure(key);
      }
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
      _recordCacheRead(key, slot, local);
      if (local != null && !slot.value.hasData) {
        slot.seedUntyped(
          local,
          fallbackUpdatedAt: cachedCoreSlotTimestamp(local) ?? _now(),
          stale: key.revalidatePersistedOnOpen,
        );
      }
    } on Object {
      if (_isCurrent(epoch) && !slot.isDisposed) {
        _recordCacheFailure(key);
      }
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
    // 在座位页提交时，预约记录可能尚未打开，仍需只读核对首页。
    var verifyBookings = resource == 'libbook';
    for (final entry in _dynamicRegistry.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource)) continue;
      final slot = entry.value;
      if (entry.key is LibraryLoansKey) {
        slot.markStale();
        continue;
      }
      slot.reset();
      if (slot.isVisible) {
        if (entry.key is LibbookBookingsKey) verifyBookings = false;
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
    if (verifyBookings) {
      const key = LibbookBookingsKey();
      reads.add(
        _loadDynamicSlot(
          key,
          _dynamicRegistry.slot<ReadResult<LibBookBookingsPage>>(key),
          userInitiated: false,
          forceRefresh: true,
        ),
      );
    }
    await Future.wait(reads);
  }
}
