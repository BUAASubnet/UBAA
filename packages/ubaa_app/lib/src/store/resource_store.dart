import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, VoidCallback;
import 'package:ubaa_app/domain.dart';

import '../host/coordinators/telemetry_recorder.dart';
import '../bridge/bridge_adapter.dart';
import 'package:ubaa_app/platform.dart' show LocalDiagnostics;

import 'dynamic_slot_registry.dart';
import 'resource_diagnostics.dart';
import 'home_todo_coordinator.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'local_slot_hydrator.dart';
import 'resource_store_helpers.dart';
import 'resource_store_slots.dart';

export 'resource_store_helpers.dart' show HomeTodosReadiness;

/// 唯一客户端响应式资源镜像，管理 ~10 个核心常驻槽与引用计数动态槽位。
final class ResourceStore with CoreResourceSlots {
  ResourceStore({
    BridgeSessionClient? client,
    String? accountId,
    LocalDiagnostics? diagnostics,
    this.telemetry,
    Duration dynamicEvictionDuration = const Duration(seconds: 60),
    DateTime Function()? now,
    this.onDynamicEvicted,
  }) : diagnostics =
           diagnostics ?? telemetry?.diagnostics ?? LocalDiagnostics(),
       _boundClient = client,
       _accountId = accountId,
       _now = now ?? clock.now {
    _dynamicRegistry = DynamicSlotRegistry(
      evictionDuration: dynamicEvictionDuration,
      now: _now,
      onEvicted: onDynamicEvicted,
    );
    for (final id in CoreSlotId.values) {
      _observe(_coreSlots[id] = createCoreResourceSlot(id), id);
    }
  }

  static const Duration defaultEvictionDuration = Duration(seconds: 60);

  final LocalDiagnostics diagnostics;
  final HostTelemetryRecorder? telemetry;

  void _observe(ResourceSlot<dynamic> slot, Object key) {
    slot.onFailure ??= resourceFailure(diagnostics, key);
    final recorder = telemetry;
    if (recorder == null || slot.onRemoteResult != null) return;
    final feature = resourceFeature(key);
    slot.onRemoteResult = (data, elapsed, error, cause, stack) {
      if (!_disposed && !_stopped) {
        recorder.read(
          feature,
          elapsed,
          data: data,
          error: error,
          cause: cause,
          stack: stack,
        );
      }
    };
  }

  final BridgeSessionClient? _boundClient;
  BridgeSessionClient? get _client => _stopped ? null : _boundClient;
  bool _stopped = false;
  final DateTime Function() _now;
  final void Function(DynamicResourceKey key)? onDynamicEvicted;
  void Function(CoreSlotId id, Object data)? onCoreDataUpdated;
  void Function(AccountScope scope)? onAccountScopeUpdated;
  Future<void> Function({required bool forceRefresh})? onLoadCourseHub;
  void Function(UiError error)? onUpdateRequired;
  VoidCallback? onBusinessCacheCleared;
  VoidCallback? onExternalAgendaChanged;
  AgendaService? get agendaService => _homeTodos.agendaService;
  set agendaService(AgendaService? service) =>
      _homeTodos.setAgendaService(service);
  void setAgendaService(AgendaService? service, {AgendaFailure? failure}) =>
      _homeTodos.setAgendaService(service, failure: failure);

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots =
      <CoreSlotId, ResourceSlot<dynamic>>{};
  final ValueNotifier<int> _reminderDynamicRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> _dormitoryBindingRevision = ValueNotifier<int>(0);
  ValueListenable<int> get dormitoryBindingRevision =>
      _dormitoryBindingRevision;
  late final DynamicSlotRegistry _dynamicRegistry;
  late final _homeTodos = HomeTodoCoordinator(
    _coreSlots,
    now: _now,
    accountId: () => _accountId,
    accountScope: () => _accountScope,
    bootstrapCurrentWeek: () => _bootstrapCurrentWeek,
    session: _currentSession,
    refreshCoreSlot: (id, {required userInitiated, required forceRefresh}) =>
        refreshCoreSlot(
          id,
          userInitiated: userInitiated,
          forceRefresh: forceRefresh,
          prepareRetry: false,
        ),
  );
  late final _slotHydrator = LocalSlotHydrator(
    _coreSlots,
    _dynamicRegistry,
    _homeTodos,
    session: _currentSession,
    now: _now,
    onCoreDataUpdated: (id, data) => onCoreDataUpdated?.call(id, data),
    rebuildCourseHubSnapshot: rebuildCourseHubSnapshot,
    refreshCoreSlot: refreshCoreSlot,
    loadDynamicSlot: _loadDynamicEntry,
    telemetry: telemetry,
  );

  int _accountEpoch = 0;
  int _sessionGeneration = 0;
  final String? _accountId;
  AccountScope _accountScope = initialAccountScope;
  Week? _bootstrapCurrentWeek;
  ReadResult<WeeklySchedule>? _bootstrapWeekSchedule;
  final CourseHubState courseHubState = CourseHubState();
  bool _homeLocalHydrated = false;
  bool _disposed = false;

  int get lastSeenMutationSeq => _slotHydrator.lastSeenMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get sessionGeneration => _sessionGeneration;
  int get activeDynamicSlotCount => _dynamicRegistry.count;
  bool get isDisposed => _disposed;
  Week? get bootstrapCurrentWeek => _bootstrapCurrentWeek;
  ReadResult<WeeklySchedule>? get bootstrapWeekSchedule =>
      _bootstrapWeekSchedule;
  ValueListenable<HomeTodosReadiness> get homeTodosReadiness =>
      _homeTodos.readiness;
  ValueListenable<int> get reminderDynamicRevision => _reminderDynamicRevision;
  BridgeSessionClient? get activeBridgeClient => _client;
  DateTime currentTimestamp() => _now();
  AccountScope get accountScopeSnapshot => _accountScope;
  set accountScopeSnapshot(AccountScope value) => setAccountScope(value);

  ({BridgeSessionClient? client, int generation, bool disposed})
  _currentSession() =>
      (client: _client, generation: _sessionGeneration, disposed: _disposed);

  void setAccountScope(AccountScope scope, {bool hydrateLocal = true}) {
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
    if (!hydrateLocal) return;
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
  ) => _slotHydrator.reloadOneLocalSlot(client, id, epoch);
  bool hasDynamicSlot(DynamicResourceKey key) => _dynamicRegistry.contains(key);

  void setYgdkReminderSettings(YgdkReminderSettings settings) =>
      _homeTodos.setReminderSettings(settings);

  @override
  ResourceSlot<dynamic> coreSlot(CoreSlotId id) => _coreSlots[id]!;

  /// 无订阅的槽位在宽限期结束后回收，仍新鲜的数据保留至自身时效结束。
  ResourceSlot<T> dynamicSlot<T>(DynamicResourceKey key) {
    final slot = _dynamicRegistry.slot<T>(key);
    _observe(slot, key);
    return slot;
  }

  /// 在切入 `AppPhase.home` 前同步灌入冷启动快照（零网络、零骨架闪屏）。
  void seedFromBootstrap(BootstrapData snapshot) {
    if (_disposed) return;
    final at = snapshot.fetchedAt ?? _now();
    _slotHydrator.seedFromBootstrap(snapshot);
    _accountEpoch = snapshot.accountEpoch;
    _bootstrapCurrentWeek = snapshot.currentWeek;
    _bootstrapWeekSchedule = snapshot.weekSchedule;
    if (snapshot.todaySchedule case final today?) {
      scheduleToday.seed(
        today,
        updatedAt: today.evidence?.fetchedAt ?? at,
        stale: true,
        preserveNewer: true,
      );
    }
    if (snapshot.weekSchedule case final week?) {
      scheduleWeek.seed(
        week,
        updatedAt: week.evidence?.fetchedAt ?? at,
        stale: true,
        preserveNewer: true,
      );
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
        updatedAt: identity.fetchedAtTime,
        stale: true,
        preserveNewer: true,
      );
    }
  }

  /// 切入首页前纯本地回填首页 SQLite 槽位（零网络），保证首帧与后续本地重算见到完整槽位。
  Future<void> hydrateHomeLocalCache() async {
    if (_disposed || _client == null) return;
    final epoch = _sessionGeneration;
    await reloadSqliteBackedFromLocalCache(kHomeLocalHydrationSlots, true);
    if (!_disposed && epoch == _sessionGeneration) {
      _homeLocalHydrated = true;
    }
  }

  /// 进入首页后先从本地 SQLite 回填缓存，再触发核心首页槽位静默重验（不转圈、不闪空）。
  Future<void> revalidateHomeOnStartup() async {
    if (_disposed || _client == null) return;
    final epoch = _sessionGeneration;
    const scopeGatedSlots = <CoreSlotId>{
      CoreSlotId.exams,
      CoreSlotId.ygdk,
      CoreSlotId.bykcChosen,
      CoreSlotId.cgyyOrders,
    };
    Future<void> loadSlot(CoreSlotId id, bool silent) => refreshCoreSlot(
      id,
      userInitiated: false,
      forceRefresh: false,
      preferSilentWhenEmpty:
          silent && (id == CoreSlotId.signinToday || id == CoreSlotId.ygdk),
    );
    final otherTasks = <Future<void>>[];
    await _homeTodos.trackHomeLoad((client, epoch) async {
      if (!_homeLocalHydrated) {
        await reloadSqliteBackedFromLocalCache(kHomeLocalHydrationSlots, true);
        if (_disposed || epoch != _sessionGeneration) return;
        _homeLocalHydrated = true;
      }
      final silent = homeTodos.value.hasData || scheduleToday.value.hasData;
      final todoTasks = <Future<void>>[];
      if (homeAccountScopeResolved(_accountScope)) {
        final startup = filterSlotsForAccountScope(
          kHomeStartupSlots,
          _accountScope,
        );
        for (final id in startup) {
          (kHomeTodoSourceSlots.contains(id) ? todoTasks : otherTasks).add(
            loadSlot(id, silent),
          );
        }
      } else {
        for (final id in kHomeStartupSlots) {
          if (scopeGatedSlots.contains(id)) continue;
          (kHomeTodoSourceSlots.contains(id) ? todoTasks : otherTasks).add(
            loadSlot(id, silent),
          );
        }
        // 新登录未识别学段/校区时先查门户身份，再只拉当前账号适用的业务槽位，
        // 避免研究生/杭州账号首屏先拉不适用功能并闪现“部分更新失败”。
        todoTasks.add(() async {
          await loadSlot(CoreSlotId.portalIdentity, silent);
          if (_disposed || epoch != _sessionGeneration) return;
          try {
            final resolved = await client.accountScope();
            if (_disposed || epoch != _sessionGeneration) return;
            setAccountScope(resolved);
            onAccountScopeUpdated?.call(resolved);
          } on Object {
            // 读取范围失败时沿用已有范围继续加载。
          }
          final gated = filterSlotsForAccountScope(
            scopeGatedSlots,
            _accountScope,
          );
          await Future.wait<void>([
            for (final id in gated) loadSlot(id, silent),
          ]);
        }());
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
    // 首页启动数据就绪后，后台静默确保本学期完整课表已落本地 SQLite，
    // 让后续打开课表、切周与学习页都能直接命中整学期缓存。
    if (!_disposed &&
        epoch == _sessionGeneration &&
        !importedSchedule.value.hasData) {
      unawaited(
        refreshCoreSlot(
          CoreSlotId.importedSchedule,
          userInitiated: false,
          forceRefresh: false,
        ),
      );
    }
  }

  /// 前台恢复或切 Tab 时仅重验可见且超过 `staleTime` 的已初始化槽位。
  Future<void> revalidateStaleVisible({bool supersedeInFlight = false}) async {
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
              supersedeInFlight: supersedeInFlight,
            ))
          refreshCoreSlot(
            entry.key,
            userInitiated: false,
            forceRefresh: false,
            supersedeInFlight: supersedeInFlight,
          ),
    ];
    for (final entry in _dynamicRegistry.entries.toList()) {
      final slot = entry.value;
      if (shouldRevalidateSlot(
        slot,
        current,
        supersedeInFlight: supersedeInFlight,
      )) {
        tasks.add(
          _loadDynamicEntry(
            entry.key,
            slot,
            userInitiated: false,
            forceRefresh: false,
            supersedeInFlight: supersedeInFlight,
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

  /// 进程内助手变更学校缓存后，重读本地 SQLite 槽位并将动态槽位标脏或回填。
  Future<void> reloadAllLocalAndMarkDynamicStale() async {
    await _slotHydrator.reloadAllLocalAndMarkDynamicStale();
    notifyDormitoryBindingChanged();
  }

  Future<void> reloadSqliteBackedFromLocalCache([
    Iterable<CoreSlotId>? targets,
    bool markStale = false,
    bool allowDuringInFlight = false,
    bool markStaleOnMissing = false,
    String? scopeKey,
  ]) => _slotHydrator.reloadSqliteBackedFromLocalCache(
    targets,
    markStale,
    allowDuringInFlight,
    markStaleOnMissing,
    scopeKey,
  );

  static bool _affectsLocalRemindersDynamicKey(DynamicResourceKey key) =>
      key is LibraryLoansKey ||
      key is LibbookBookingsKey ||
      (key is CgyyOrdersKey && key.hangzhou);

  static bool _affectsLocalRemindersResource(String resource) =>
      resource == 'library_loans' ||
      resource == 'libbook' ||
      resource == 'hangzhou_cgyy';

  void _bumpReminderDynamicRevision() {
    if (!_disposed) {
      _reminderDynamicRevision.value = _reminderDynamicRevision.value + 1;
    }
  }

  /// 通知电表绑定缓存可能发生保存、失效或清理，触发后台授权协调器重新对齐。
  void notifyDormitoryBindingChanged() {
    if (!_disposed) {
      _dormitoryBindingRevision.value = _dormitoryBindingRevision.value + 1;
    }
  }

  /// 处理来自 Rust StreamSink 的 `ResourceUpdated` 推送事件。
  Future<void> onResourceUpdated(
    String resource, {
    required int mutationSeq,
    required bool batchFinal,
    String? scopeKey,
  }) async {
    await _slotHydrator.onResourceUpdated(
      resource,
      mutationSeq: mutationSeq,
      batchFinal: batchFinal,
      scopeKey: scopeKey,
    );
    if (!_disposed && batchFinal && _affectsLocalRemindersResource(resource)) {
      _bumpReminderDynamicRevision();
    }
    if (!_disposed && batchFinal && resource == 'dormitory') {
      notifyDormitoryBindingChanged();
    }
  }

  bool _hasHomeTodoError() =>
      slotHasError(homeTodos.value) ||
      filterSlotsForAccountScope(
        kHomeTodoSourceSlots,
        _accountScope,
      ).any((id) => slotHasError(_coreSlots[id]!.value));

  bool hasHomeError() =>
      slotHasError(scheduleToday.value) || _hasHomeTodoError();

  void prepareManualRetry() {
    final client = _client;
    if (_disposed || client == null) return;
    client.prepareManualRetry();
  }

  Future<void> refreshCoreSlot(
    CoreSlotId id, {
    bool userInitiated = true,
    bool forceRefresh = true,
    bool preferSilentWhenEmpty = false,
    bool supersedeInFlight = false,
    String? scopeKey,
    bool prepareRetry = true,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    if (id == CoreSlotId.courseHub) {
      await onLoadCourseHub?.call(forceRefresh: forceRefresh);
      return;
    }
    if (id == CoreSlotId.homeTodos) {
      if (userInitiated && prepareRetry && _hasHomeTodoError()) {
        client.prepareManualRetry();
      }
      await _homeTodos.refreshHomeTodos(
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (id == CoreSlotId.importedSchedule) {
      scopeKey = _slotHydrator.selectScheduleImportScope(scopeKey);
    }
    await _loadCoreSlot(
      id,
      client,
      userInitiated: userInitiated,
      forceRefresh: forceRefresh,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
      scopeKey: scopeKey,
      supersedeInFlight: supersedeInFlight,
      prepareRetry: prepareRetry,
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
          agendaService != null) {
        unawaited(refreshCourseHubAssignmentOverrides(agendaService));
      }
    }
  }

  Future<void> hydrateDynamicIfEmpty<T>(DynamicResourceKey key) async {
    final client = _client;
    if (_disposed ||
        client == null ||
        key.backing != ResourceBacking.sqliteBacked) {
      return;
    }
    final slot = dynamicSlot<T>(key);
    if (slot.value.hasData) return;
    await _slotHydrator.hydrateDynamicIfEmpty(
      client,
      key,
      slot,
      _sessionGeneration,
    );
  }

  Future<void> refreshDynamicSlot<T>(
    DynamicResourceKey key, {
    bool userInitiated = false,
    bool forceRefresh = false,
    bool supersedeInFlight = false,
    bool prepareRetry = true,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final slot = dynamicSlot<T>(key);
    await _loadDynamicEntry(
      key,
      slot,
      userInitiated: userInitiated,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
      prepareRetry: prepareRetry,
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
    bool prepareRetry = false,
  }) async {
    final slot = _coreSlots[id]!;
    final epoch = _sessionGeneration;
    final hadErrorBeforeHydrate = slotHasError(slot.value);
    if (!slot.value.hasData &&
        (!forceRefresh || userInitiated) &&
        id.backing == ResourceBacking.sqliteBacked) {
      await _slotHydrator.reloadOneLocalSlot(
        client,
        id,
        epoch,
        markStale: true,
      );
      if (_disposed ||
          _client == null ||
          epoch != _sessionGeneration ||
          slot.isDisposed) {
        return;
      }
    }
    await slot.loadUntyped(
      beforeFetch:
          userInitiated &&
              prepareRetry &&
              (hadErrorBeforeHydrate || slotHasError(slot.value))
          ? prepareManualRetry
          : null,
      fetcher: (cancel) async {
        final read = await client.fetchCoreSlot(
          id,
          forceRefresh: forceRefresh,
          cancellation: cancel,
          scopeKey: scopeKey,
        );
        if (id == CoreSlotId.spocAssignments &&
            shouldRetainCompleteSpoc(slot.value.data, read)) {
          throw (read as ReadResult<SpocAssignments>).partialError!;
        }
        if (kHomeTodoSourceSlots.contains(id)) {
          keepCompleteOnUnobservedRead(slot.value.data, read);
        }
        return read;
      },
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
    );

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
    bool prepareRetry = false,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    final hadErrorBeforeHydrate = slotHasError(slot.value);
    if ((!forceRefresh || userInitiated) &&
        !slot.value.hasData &&
        key.backing == ResourceBacking.sqliteBacked) {
      await _slotHydrator.hydrateDynamicIfEmpty(client, key, slot, epoch);
    }
    if (_disposed ||
        _client == null ||
        epoch != _sessionGeneration ||
        slot.isDisposed) {
      return;
    }
    await slot.loadUntyped(
      beforeFetch:
          userInitiated &&
              prepareRetry &&
              (hadErrorBeforeHydrate || slotHasError(slot.value))
          ? prepareManualRetry
          : null,
      fetcher: (cancel) async {
        final read = await _fetchDynamicWithClient(
          client,
          key,
          forceRefresh: forceRefresh,
          cancellation: cancel,
        );
        if (key is CgyyOrdersKey && !key.hangzhou) {
          keepCompleteOnUnobservedRead(slot.value.data, read);
        }
        return read;
      },
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
      supersedeInFlight: supersedeInFlight,
    );

    if (!_disposed && epoch == _sessionGeneration) {
      _reportSlotError(slot);
      if (_affectsLocalRemindersDynamicKey(key) &&
          slot.value.data != null &&
          slot.value.issue == null) {
        _bumpReminderDynamicRevision();
      }
      if (key is DormitoryKey) {
        notifyDormitoryBindingChanged();
      }
    }
  }

  Future<Object?> _fetchDynamicWithClient(
    BridgeSessionClient client,
    DynamicResourceKey key, {
    required bool forceRefresh,
    RequestCancellation? cancellation,
  }) => switch (key) {
    RepairListKey(:final kind, :final start, :final end) =>
      switch (client.repair) {
        final service? => service.list(
          RepairListQuery(kind: kind, start: start, end: end),
        ),
        null => throw const UiError(
          code: UbaaErrorCode.unsupported,
          title: '暂不支持随手拍',
          message: '此版本暂不支持随手拍',
        ),
      },
    DormitoryKey() => client.fetchDormitorySnapshot(),
    HealthCloudKey(:final year) => client.fetchHealthCloudPage(year: year),
    IhomeConfigKey() => switch (client.ihome) {
      final service? => service.config(),
      null => throw const UiError(
        code: UbaaErrorCode.unsupported,
        title: '暂不支持 iHome',
        message: '此版本暂不支持 iHome',
      ),
    },
    _ => client.fetchDynamicSlot(
      key,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    ),
  };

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

  /// 写操作完成后刷新当前可见且匹配 [resource] 的动态槽位，返回首个失败错误（若有）。
  Future<UiError?> refreshVisibleDynamicResource(
    String resource, {
    bool userInitiated = true,
    bool forceRefresh = true,
  }) async {
    if (_disposed || _client == null) return null;
    final targets = [
      for (final entry in _dynamicRegistry.entries.toList())
        if (entry.value.isVisible &&
            matchesDynamicResource(entry.key, resource))
          entry,
    ];
    await Future.wait<void>([
      for (final entry in targets)
        _loadDynamicEntry(
          entry.key,
          entry.value,
          userInitiated: userInitiated,
          forceRefresh: forceRefresh,
        ),
    ]);
    for (final entry in targets) {
      if (entry.value.value.issue case final issue?) return issue;
    }
    return null;
  }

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
    if (_affectsLocalRemindersResource(resource)) {
      _bumpReminderDynamicRevision();
    }
    if (resource == 'dormitory') {
      notifyDormitoryBindingChanged();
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
    _bootstrapCurrentWeek = null;
    _bootstrapWeekSchedule = null;
    _homeLocalHydrated = false;
    _homeTodos.reset();
    _dynamicRegistry.clear();
    for (final entry in _coreSlots.entries) {
      if (entry.key == CoreSlotId.importedSchedule) continue;
      entry.value.reset();
    }
    rebuildCourseHubSnapshot();
    notifyDormitoryBindingChanged();
    onBusinessCacheCleared?.call();
  }

  void stopAcceptingRequests() => _stopped = true;

  bool _cancelled = false;
  void stopRequests() {
    if (_cancelled) return;
    _cancelled = true;
    stopAcceptingRequests();
    _sessionGeneration++;
    for (final slot in [
      ..._coreSlots.values,
      ..._dynamicRegistry.entries.map((entry) => entry.value),
    ]) {
      if (slot.hasInFlight) slot.cancelInFlight();
    }
    _dynamicRegistry.dispose();
  }

  void dispose() {
    if (_disposed) return;
    stopRequests();
    _disposed = true;
    for (final slot in _coreSlots.values) {
      slot.dispose();
    }
    _reminderDynamicRevision.dispose();
    _dormitoryBindingRevision.dispose();
    _homeTodos.dispose();
  }
}

extension ResourceStoreWrites on ResourceStore {
  /// 撤下受影响的旧操作，并只读核对学校结果。
  Future<void> reconcileAfterWrite(String resource, {int? mutationSeq}) =>
      _slotHydrator.reconcileAfterWrite(resource, mutationSeq: mutationSeq);
}

/// 日程页与助手使用同一份当前学期判断。
extension AgendaTerm on ResourceStore {
  String get currentAgendaTerm {
    final weeks = scheduleWeeks.value.data?.data;
    if (weeks != null) {
      for (final week in weeks) {
        if (week.term.trim().isNotEmpty) {
          return week.term.trim();
        }
      }
    }
    if (_bootstrapCurrentWeek case final week?
        when week.term.trim().isNotEmpty) {
      return week.term.trim();
    }
    final terms = scheduleTerms.value.data?.data;
    if (terms != null) {
      for (final term in terms) {
        if (term.selected && term.itemCode.trim().isNotEmpty) {
          return term.itemCode.trim();
        }
      }
    }
    return '';
  }
}
