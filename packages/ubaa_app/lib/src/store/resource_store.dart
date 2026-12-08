import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, VoidCallback;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';

final class _DynamicSlotEntry {
  _DynamicSlotEntry(this.slot);

  final ResourceSlot<dynamic> slot;
  Timer? evictionTimer;
}

/// 首页待办可使用启动快照，或等待本轮拉取结束后解释空结果。
enum HomeTodosReadiness { waiting, settled, cached }

/// 唯一客户端响应式资源镜像，管理 ~10 个核心常驻槽与引用计数动态槽位。
final class ResourceStore {
  ResourceStore({
    BridgeSessionClient? client,
    Duration dynamicEvictionDuration = const Duration(seconds: 60),
    DateTime Function()? now,
    this.onDynamicEvicted,
  }) : _client = client,
       _dynamicEvictionDuration = dynamicEvictionDuration,
       _now = now ?? clock.now {
    for (final id in CoreSlotId.values) {
      _coreSlots[id] = _createCoreSlot(id);
    }
  }

  static const Duration defaultEvictionDuration = Duration(seconds: 60);

  BridgeSessionClient? _client;
  final Duration _dynamicEvictionDuration;
  final DateTime Function() _now;
  final void Function(DynamicResourceKey key)? onDynamicEvicted;
  void Function(CoreSlotId id, Object data)? onCoreDataUpdated;
  Future<void> Function({required bool forceRefresh})? onLoadCourseHub;
  VoidCallback? onBusinessCacheCleared;
  VoidCallback? onExternalAgendaChanged;
  AgendaService? agendaService;

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots =
      <CoreSlotId, ResourceSlot<dynamic>>{};
  final Map<DynamicResourceKey, _DynamicSlotEntry> _dynamicSlots =
      <DynamicResourceKey, _DynamicSlotEntry>{};

  int _lastSeenCacheMutationSeq = 0;
  int _lastSeenAgendaFingerprint = 0;
  String? _scheduleImportScope;
  int _accountEpoch = 0;
  int _sessionGeneration = 0;
  String? _accountId;
  YgdkReminderSettings _ygdkReminder = const YgdkReminderSettings();
  AccountScope _accountScope = AccountScope.initial;
  final _homeTodosReadiness = ValueNotifier(HomeTodosReadiness.waiting);
  int _homeLoadsInFlight = 0;
  final CourseHubState courseHubState = CourseHubState();
  bool _disposed = false;

  int get lastSeenMutationSeq => _lastSeenCacheMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get sessionGeneration => _sessionGeneration;
  int get activeDynamicSlotCount => _dynamicSlots.length;
  bool get isDisposed => _disposed;
  ValueListenable<HomeTodosReadiness> get homeTodosReadiness =>
      _homeTodosReadiness;
  BridgeSessionClient? get activeBridgeClient => _client;
  DateTime currentTimestamp() => _now();
  AccountScope get accountScopeSnapshot => _accountScope;
  set accountScopeSnapshot(AccountScope value) => _accountScope = value;
  Future<void> reloadLocalCoreSlot(
    BridgeSessionClient client,
    CoreSlotId id,
    int epoch,
  ) => _reloadOneLocalSlot(client, id, epoch);
  bool hasDynamicSlot(DynamicResourceKey key) => _dynamicSlots.containsKey(key);

  void setYgdkReminderSettings(YgdkReminderSettings settings) {
    _ygdkReminder = settings;
  }

  // 常驻核心槽位强类型访问器
  ResourceSlot<FeatureResult> get scheduleToday =>
      _core<FeatureResult>(CoreSlotId.scheduleToday);
  ResourceSlot<FeatureResult> get scheduleWeek =>
      _core<FeatureResult>(CoreSlotId.scheduleWeek);
  ResourceSlot<FeatureResult> get scheduleWeeks =>
      _core<FeatureResult>(CoreSlotId.scheduleWeeks);
  ResourceSlot<FeatureResult> get scheduleTerms =>
      _core<FeatureResult>(CoreSlotId.scheduleTerms);
  ResourceSlot<List<HomeTodo>> get homeTodos =>
      _core<List<HomeTodo>>(CoreSlotId.homeTodos);
  ResourceSlot<FeatureResult> get spocAssignments =>
      _core<FeatureResult>(CoreSlotId.spocAssignments);
  ResourceSlot<FeatureResult> get judgeSummaries =>
      _core<FeatureResult>(CoreSlotId.judgeSummaries);
  ResourceSlot<CourseHubSnapshot> get courseHub =>
      _core<CourseHubSnapshot>(CoreSlotId.courseHub);
  ResourceSlot<UserSummary> get campusProfile =>
      _core<UserSummary>(CoreSlotId.campusProfile);
  ResourceSlot<CampusMetrics> get campusMetrics =>
      _core<CampusMetrics>(CoreSlotId.campusMetrics);
  ResourceSlot<FeatureResult> get evaluation =>
      _core<FeatureResult>(CoreSlotId.evaluation);
  ResourceSlot<FeatureResult> get ygdk => _core<FeatureResult>(CoreSlotId.ygdk);
  ResourceSlot<FeatureResult> get bykcChosen =>
      _core<FeatureResult>(CoreSlotId.bykcChosen);
  ResourceSlot<FeatureResult> get cgyyOrders =>
      _core<FeatureResult>(CoreSlotId.cgyyOrders);
  ResourceSlot<FeatureResult> get signinToday =>
      _core<FeatureResult>(CoreSlotId.signinToday);
  ResourceSlot<FeatureResult> get exams =>
      _core<FeatureResult>(CoreSlotId.exams);
  ResourceSlot<FeatureResult> get grades =>
      _core<FeatureResult>(CoreSlotId.grades);
  ResourceSlot<List<SpocCourse>> get spocCourses =>
      _core<List<SpocCourse>>(CoreSlotId.spocCourses);
  ResourceSlot<FeatureResult> get examTerms =>
      _core<FeatureResult>(CoreSlotId.examTerms);
  ResourceSlot<PortalIdentity> get portalIdentity =>
      _core<PortalIdentity>(CoreSlotId.portalIdentity);
  ResourceSlot<NetworkUsage> get networkUsage =>
      _core<NetworkUsage>(CoreSlotId.networkUsage);
  ResourceSlot<List<CourseHubWeek>> get importedSchedule =>
      _core<List<CourseHubWeek>>(CoreSlotId.importedSchedule);

  ResourceSlot<T> _core<T>(CoreSlotId id) => _coreSlots[id]! as ResourceSlot<T>;

  ResourceSlot<dynamic> coreSlot(CoreSlotId id) => _coreSlots[id]!;

  ResourceSlot<dynamic> _createCoreSlot(CoreSlotId id) =>
      createCoreResourceSlot(id);

  /// 获取或创建引用计数动态槽位；无监听器访问也会挂上 60s 回收计时器，避免内存泄漏。
  ResourceSlot<T> dynamicSlot<T>(DynamicResourceKey key) {
    final existing = _dynamicSlots[key];
    if (existing != null) {
      if (existing.slot.listenerCount > 0) {
        existing.evictionTimer?.cancel();
        existing.evictionTimer = null;
      } else {
        existing.evictionTimer?.cancel();
        existing.evictionTimer = Timer(
          _dynamicEvictionDuration,
          () => _evictDynamicSlot(key),
        );
      }
      return existing.slot as ResourceSlot<T>;
    }
    late final _DynamicSlotEntry entry;
    final slot = ResourceSlot<T>(
      staleTime: key.staleTime,
      backing: key.backing,
      onListenerCountChanged: (count) {
        if (_disposed) return;
        if (count > 0) {
          entry.evictionTimer?.cancel();
          entry.evictionTimer = null;
        } else {
          entry.evictionTimer?.cancel();
          entry.evictionTimer = Timer(
            _dynamicEvictionDuration,
            () => _evictDynamicSlot(key),
          );
        }
      },
    );
    entry = _DynamicSlotEntry(slot);
    entry.evictionTimer = Timer(
      _dynamicEvictionDuration,
      () => _evictDynamicSlot(key),
    );
    _dynamicSlots[key] = entry;
    return slot;
  }

  void _evictDynamicSlot(DynamicResourceKey key) {
    if (_disposed) return;
    final entry = _dynamicSlots[key];
    if (entry == null || entry.slot.listenerCount > 0) return;
    entry.evictionTimer?.cancel();
    entry.evictionTimer = null;
    _dynamicSlots.remove(key);
    entry.slot.dispose();
    onDynamicEvicted?.call(key);
  }

  void attachClient(BridgeSessionClient? client, {String? accountId}) {
    _sessionGeneration++;
    _resetHomeLoad();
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
    _lastSeenCacheMutationSeq = snapshot.mutationSeq;
    _lastSeenAgendaFingerprint = snapshot.agendaChangeFingerprint;
    _accountEpoch = snapshot.accountEpoch;
    if (snapshot.todaySchedule case final today?) {
      scheduleToday.seed(
        today,
        updatedAt: at,
        stale: true,
        preserveNewer: true,
      );
    }
    if (snapshot.weekSchedule case final week?) {
      scheduleWeek.seed(week, updatedAt: at, stale: true, preserveNewer: true);
    }
    if (snapshot.mutationSeq > 0 || snapshot.homeTodos.isNotEmpty) {
      homeTodos.seed(snapshot.homeTodos, updatedAt: _now(), stale: false);
      _homeTodosReadiness.value = HomeTodosReadiness.cached;
    }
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
  Future<void> revalidateHomeOnStartup() =>
      _trackHomeLoad((client, epoch) async {
        await reloadSqliteBackedFromLocalCache(kHomeLocalHydrationSlots, true);
        if (_disposed || epoch != _sessionGeneration) return;
        final preferSilentDaily = _lastSeenCacheMutationSeq > 0;
        await Future.wait<void>([
          for (final id in filterSlotsForAccountScope(
            kHomeStartupSlots,
            _accountScope,
          ))
            refreshCoreSlot(
              id,
              userInitiated: false,
              forceRefresh: false,
              preferSilentWhenEmpty:
                  preferSilentDaily &&
                  (id == CoreSlotId.signinToday || id == CoreSlotId.ygdk),
            ),
        ]);
        if (_disposed || epoch != _sessionGeneration) return;
        await _recomputeHomeTodos(client, epoch, forceMarkFresh: true);
        if (_disposed || epoch != _sessionGeneration) return;
        _rebuildCourseHub();
      });

  /// 前台恢复或切 Tab 时仅重验可见且超过 `staleTime` 的已初始化槽位。
  Future<void> revalidateStaleVisible() async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    final current = _now();
    final tasks = <Future<void>>[];
    for (final entry in _coreSlots.entries) {
      final slot = entry.value;
      if (_shouldRevalidateSlot(slot, current)) {
        tasks.add(
          refreshCoreSlot(entry.key, userInitiated: false, forceRefresh: false),
        );
      }
    }
    for (final entry in _dynamicSlots.entries.toList()) {
      final slot = entry.value.slot;
      if (_shouldRevalidateSlot(slot, current)) {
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
      _rebuildCourseHub();
    }
  }

  bool _shouldRevalidateSlot(ResourceSlot<dynamic> slot, DateTime now) {
    if (!slot.isVisible) return false;
    final s = slot.value;
    final initialized =
        s.hasData || s.stale || s.updatedAt != null || s.issue != null;
    return initialized && slot.isStale(now);
  }

  /// 前台恢复核对 SQLite `control.mutation_seq`；若 CLI 推进水位则立即重读本地仓储并标脏被删槽位。
  Future<bool> syncMutationSeq() async {
    final client = _client;
    if (_disposed || client == null) return false;
    final epoch = _sessionGeneration;
    final watermark = await client.checkStorageWatermark();
    if (_disposed || epoch != _sessionGeneration) return false;
    final agendaChanged =
        watermark.agendaChangeFingerprint != _lastSeenAgendaFingerprint;
    final cacheChanged = watermark.cacheMutationSeq > _lastSeenCacheMutationSeq;
    if (agendaChanged)
      _lastSeenAgendaFingerprint = watermark.agendaChangeFingerprint;
    if (cacheChanged) {
      _lastSeenCacheMutationSeq = watermark.cacheMutationSeq;
      await _reloadBusinessWatermark(client, epoch);
    } else if (agendaChanged) {
      await recomputeHomeTodosLocal();
    }
    if (_disposed || epoch != _sessionGeneration) return false;
    if (agendaChanged) onExternalAgendaChanged?.call();
    return agendaChanged || cacheChanged;
  }

  Future<void> _reloadBusinessWatermark(
    BridgeSessionClient client,
    int epoch,
  ) async {
    await reloadSqliteBackedFromLocalCache(null, false, false, true);
    if (_disposed || epoch != _sessionGeneration) return;
    final dynamicReloads = <Future<void>>[];
    for (final entry in _dynamicSlots.entries.toList()) {
      if (entry.key.backing == ResourceBacking.sqliteBacked) {
        dynamicReloads.add(
          _reloadOneDynamicLocalSlot(
            client,
            entry.key,
            entry.value.slot,
            epoch,
            markStale: false,
            allowDuringInFlight: false,
            markStaleOnMissing: true,
          ),
        );
      } else {
        entry.value.slot.markStale();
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
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    final requested = (targets ?? CoreSlotId.values).toList(growable: false);
    final baseIds = requested
        .where((id) => id != CoreSlotId.homeTodos && id != CoreSlotId.courseHub)
        .toList(growable: false);
    await Future.wait<void>([
      for (final id in baseIds)
        _reloadOneLocalSlot(
          client,
          id,
          epoch,
          markStale: markStale,
          allowDuringInFlight: allowDuringInFlight,
          markStaleOnMissing: markStaleOnMissing,
          scopeKey: id == CoreSlotId.importedSchedule ? scopeKey : null,
        ),
    ]);
    if (_disposed || epoch != _sessionGeneration) return;
    final shouldUpdateTodos =
        targets == null ||
        requested.contains(CoreSlotId.homeTodos) ||
        baseIds.any(kHomeTodoSourceSlots.contains);
    if (shouldUpdateTodos) {
      await _recomputeHomeTodos(client, epoch);
      if (_disposed || epoch != _sessionGeneration) return;
    }
    _rebuildCourseHub();
  }

  Future<void> _reloadOneLocalSlot(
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
        epoch != _sessionGeneration ||
        id.backing != ResourceBacking.sqliteBacked) {
      return;
    }
    final selectedScope = _scheduleImportScope;
    final isImport = id == CoreSlotId.importedSchedule;
    if (isImport &&
        scopeKey != null &&
        selectedScope != null &&
        scopeKey != selectedScope)
      return;
    try {
      final data = await client.readLocalCoreSlot(
        id,
        scopeKey: isImport ? scopeKey ?? selectedScope : null,
      );
      if (_disposed ||
          epoch != _sessionGeneration ||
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
      final at =
          cachedCoreSlotTimestamp(data) ?? slot.value.updatedAt ?? _now();
      _applyTypedData(
        id,
        slot,
        data,
        at,
        stale: markStale,
        allowDuringInFlight: allowDuringInFlight,
      );
    } on Object {
      // 本地重读异常不覆盖既有有效视图。
    }
  }

  Future<bool> _reloadOneDynamicLocalSlot(
    BridgeSessionClient client,
    DynamicResourceKey key,
    ResourceSlot<dynamic> slot,
    int epoch, {
    required bool markStale,
    required bool allowDuringInFlight,
    required bool markStaleOnMissing,
  }) async {
    if (slot.isDisposed ||
        epoch != _sessionGeneration ||
        key.backing != ResourceBacking.sqliteBacked) {
      return false;
    }
    try {
      final local = await client.readLocalDynamicSlot(key);
      if (_disposed || epoch != _sessionGeneration || slot.isDisposed) {
        return false;
      }
      if (local == null) {
        if (markStaleOnMissing && slot.value.hasData) {
          slot.markStale();
        }
        return false;
      }
      _seedDynamicSlot(
        slot,
        local,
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
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    if (mutationSeq > _lastSeenCacheMutationSeq) {
      _lastSeenCacheMutationSeq = mutationSeq;
    }
    final affected = _coreSlotsForResource(resource);
    await reloadSqliteBackedFromLocalCache(
      affected,
      !batchFinal,
      !batchFinal,
      batchFinal,
      scopeKey,
    );
    if (_disposed || epoch != _sessionGeneration) return;
    // 关联动态槽位：SQLite 支撑槽优先本地重读（含渐进批次），绝不对扫描器资源回环触发在线重扫；
    // 仅写失效的可见非扫描槽位在终态时静默刷新一次。
    for (final entry in _dynamicSlots.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource, scopeKey: scopeKey))
        continue;
      final slot = entry.value.slot;
      if (entry.key.backing == ResourceBacking.sqliteBacked) {
        final hydrated = await _reloadOneDynamicLocalSlot(
          client,
          entry.key,
          slot,
          epoch,
          markStale: !batchFinal,
          allowDuringInFlight: !batchFinal,
          markStaleOnMissing: batchFinal,
        );
        if (_disposed || epoch != _sessionGeneration) return;
        if (!hydrated &&
            batchFinal &&
            shouldOnlineRefreshDynamicOnEvent(entry.key, resource)) {
          if (slot.isVisible) {
            unawaited(
              _loadDynamicEntry(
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
          _loadDynamicEntry(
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
      await _refreshCourseHub(
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (id == CoreSlotId.homeTodos) {
      await _refreshHomeTodos(
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (id == CoreSlotId.importedSchedule) {
      if (scopeKey != null) _scheduleImportScope = scopeKey;
      scopeKey = _scheduleImportScope;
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
        (homeTodos.value.hasData || homeTodos.isVisible)) {
      await _recomputeHomeTodos(client, epoch);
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
      _rebuildCourseHub();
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
      fetcher: (cancel) async =>
          await client.fetchCoreSlot(
                id,
                forceRefresh: forceRefresh,
                cancellation: cancel,
                scopeKey: scopeKey,
              )
              as T?,
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
    );

    if (slot is ResourceSlot<FeatureResult>) {
      await loadTyped<FeatureResult>();
    } else if (slot is ResourceSlot<UserSummary>) {
      await loadTyped<UserSummary>();
    } else if (slot is ResourceSlot<PortalIdentity>) {
      await loadTyped<PortalIdentity>();
    } else if (slot is ResourceSlot<CampusMetrics>) {
      await loadTyped<CampusMetrics>();
    } else if (slot is ResourceSlot<NetworkUsage>) {
      await loadTyped<NetworkUsage>();
    } else if (slot is ResourceSlot<List<SpocCourse>>) {
      await loadTyped<List<SpocCourse>>();
    } else if (slot is ResourceSlot<List<CourseHubWeek>>) {
      await loadTyped<List<CourseHubWeek>>();
    }
    if (_disposed) return;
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
      try {
        final local = await client.readLocalDynamicSlot(key);
        if (_disposed || epoch != _sessionGeneration || slot.isDisposed) return;
        if (local != null && !slot.value.hasData) {
          _seedDynamicSlot(slot, local);
        }
      } on Object {
        // 本地回填失败时继续在线拉取。
      }
    }
    if (_disposed || epoch != _sessionGeneration || slot.isDisposed) return;
    Future<void> loadTyped<T>() => (slot as ResourceSlot<T>).load(
      fetcher: (cancel) async =>
          await client.fetchDynamicSlot(
                key,
                forceRefresh: forceRefresh,
                cancellation: cancel,
              )
              as T?,
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
    );

    if (slot is ResourceSlot<FeatureResult>) {
      await loadTyped<FeatureResult>();
    } else if (slot is ResourceSlot<BhpanPage>) {
      await loadTyped<BhpanPage>();
    } else if (slot is ResourceSlot<List<LibraryLoan>>) {
      await loadTyped<List<LibraryLoan>>();
    } else if (slot is ResourceSlot<List<PrintDocument>>) {
      await loadTyped<List<PrintDocument>>();
    }
  }

  void _seedDynamicSlot(
    ResourceSlot<dynamic> slot,
    Object data, {
    bool stale = true,
    bool allowDuringInFlight = false,
  }) => applyTypedDynamicSlotData(
    slot,
    data,
    _now(),
    stale: stale,
    allowDuringInFlight: allowDuringInFlight,
  );

  /// 仅用当前客户端本地槽位与离线日程重算 `homeTodos`，零网络请求。
  Future<void> recomputeHomeTodosLocal() async {
    final client = _client;
    if (_disposed || client == null) return;
    await _recomputeHomeTodos(client, _sessionGeneration);
  }

  /// 写操作完成后按资源域就地重刷活跃的动态槽位，并将保活中或由页面流控接管的槽位标脏。
  void invalidateDynamicMatching(String resource) {
    if (_disposed) return;
    for (final entry in _dynamicSlots.entries.toList()) {
      if (!matchesDynamicResource(entry.key, resource)) continue;
      if (entry.value.slot.isVisible && entry.key.autoRefreshOnEvent) {
        unawaited(
          _loadDynamicEntry(
            entry.key,
            entry.value.slot,
            userInitiated: false,
            forceRefresh: true,
            supersedeInFlight: true,
          ),
        );
      } else {
        entry.value.slot.cancelInFlight();
        entry.value.slot.markStale();
      }
    }
  }

  Future<void> _refreshHomeTodos({
    required bool userInitiated,
    required bool forceRefresh,
  }) => _trackHomeLoad((client, epoch) async {
    await Future.wait<void>([
      for (final id in filterSlotsForAccountScope(
        kHomeTodoSourceSlots,
        _accountScope,
      ))
        refreshCoreSlot(
          id,
          userInitiated: userInitiated,
          forceRefresh: forceRefresh,
        ),
    ]);
    if (_disposed || epoch != _sessionGeneration) return;
    await _recomputeHomeTodos(
      client,
      epoch,
      forceMarkFresh: true,
      allowDirectCoreSlotFetch: true,
    );
  });

  Future<void> _trackHomeLoad(
    Future<void> Function(BridgeSessionClient client, int epoch) load,
  ) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    _homeLoadsInFlight++;
    if (_homeTodosReadiness.value != HomeTodosReadiness.cached) {
      _homeTodosReadiness.value = HomeTodosReadiness.waiting;
    }
    try {
      await load(client, epoch);
    } finally {
      if (!_disposed && epoch == _sessionGeneration) {
        _homeLoadsInFlight--;
        if (_homeLoadsInFlight == 0 &&
            _homeTodosReadiness.value != HomeTodosReadiness.cached) {
          _homeTodosReadiness.value = HomeTodosReadiness.settled;
        }
      }
    }
  }

  Future<void> _recomputeHomeTodos(
    BridgeSessionClient client,
    int epoch, {
    bool forceMarkFresh = false,
    bool allowDirectCoreSlotFetch = false,
  }) async {
    try {
      final projected = await client.projectHomeTodos(
        request: _buildHomeTodoRequest(),
      );
      if (_disposed || epoch != _sessionGeneration) return;
      if (projected != null) {
        homeTodos.seed(projected, updatedAt: _now(), stale: false);
        return;
      }
      final fallback = allowDirectCoreSlotFetch
          ? await client.fetchCoreSlot(CoreSlotId.homeTodos, forceRefresh: true)
          : await client.readLocalCoreSlot(CoreSlotId.homeTodos);
      if (_disposed || epoch != _sessionGeneration) return;
      if (fallback is List<HomeTodo>) {
        homeTodos.seed(fallback, updatedAt: _now(), stale: false);
      } else if (forceMarkFresh && homeTodos.value.hasData) {
        homeTodos.seed(homeTodos.value.data!, updatedAt: _now(), stale: false);
      }
    } on Object {
      if (_disposed || epoch != _sessionGeneration) return;
      if (forceMarkFresh && homeTodos.value.hasData) {
        homeTodos.seed(homeTodos.value.data!, updatedAt: _now(), stale: false);
      }
    }
  }

  HomeTodoRequest _buildHomeTodoRequest() => buildHomeTodoRequestFromSlots(
    _coreSlots,
    now: _now(),
    accountId: _accountId,
    reminder: _ygdkReminder,
  );

  Future<void> _refreshCourseHub({
    required bool userInitiated,
    required bool forceRefresh,
  }) =>
      onLoadCourseHub?.call(forceRefresh: forceRefresh) ?? Future<void>.value();

  void _rebuildCourseHub() => rebuildCourseHubSnapshot();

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

  void _applyTypedData(
    CoreSlotId id,
    ResourceSlot<dynamic> slot,
    Object data,
    DateTime at, {
    required bool stale,
    bool allowDuringInFlight = false,
  }) {
    applyTypedCoreSlotData(
      id,
      slot,
      data,
      at,
      stale: stale,
      allowDuringInFlight: allowDuringInFlight,
    );
    onCoreDataUpdated?.call(id, data);
  }

  List<CoreSlotId> _coreSlotsForResource(String resource) =>
      coreSlotsForResource(resource);

  /// 清理可淘汰业务缓存槽位，保留持久化 `user_state`（如导入课表）。
  void clearBusinessSlots() {
    _sessionGeneration++;
    _resetHomeLoad();
    for (final entry in _dynamicSlots.values) {
      entry.evictionTimer?.cancel();
      entry.evictionTimer = null;
      entry.slot.dispose();
    }
    _dynamicSlots.clear();
    for (final entry in _coreSlots.entries) {
      if (entry.key == CoreSlotId.importedSchedule) continue;
      entry.value.reset();
    }
    _rebuildCourseHub();
    onBusinessCacheCleared?.call();
  }

  /// 清空全部槽位状态并取消所有动态槽位回收计时器（退出/切号零泄漏）。
  void resetAll() {
    _sessionGeneration++;
    _resetHomeLoad();
    for (final entry in _dynamicSlots.values) {
      entry.evictionTimer?.cancel();
      entry.evictionTimer = null;
      entry.slot.dispose();
    }
    _dynamicSlots.clear();
    for (final slot in _coreSlots.values) {
      slot.reset();
    }
    _lastSeenCacheMutationSeq = 0;
    _lastSeenAgendaFingerprint = 0;
    _scheduleImportScope = null;
    _accountEpoch = 0;
    _ygdkReminder = const YgdkReminderSettings();
    _accountScope = AccountScope.initial;
    courseHubState.reset();
  }

  void _resetHomeLoad() {
    _homeLoadsInFlight = 0;
    _homeTodosReadiness.value = HomeTodosReadiness.waiting;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _sessionGeneration++;
    _client = null;
    for (final entry in _dynamicSlots.values) {
      entry.evictionTimer?.cancel();
      entry.evictionTimer = null;
      entry.slot.dispose();
    }
    _dynamicSlots.clear();
    for (final slot in _coreSlots.values) {
      slot.dispose();
    }
    _coreSlots.clear();
    _homeTodosReadiness.dispose();
  }
}
