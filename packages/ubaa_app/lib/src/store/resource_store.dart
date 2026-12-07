import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../presentation/course_hub.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';

final class _DynamicSlotEntry {
  _DynamicSlotEntry(this.slot);

  final ResourceSlot<dynamic> slot;
  Timer? evictionTimer;
}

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

  static const List<CoreSlotId> _homeStartupSlots = <CoreSlotId>[
    CoreSlotId.campusProfile,
    CoreSlotId.scheduleToday,
    CoreSlotId.scheduleWeeks,
    CoreSlotId.scheduleWeek,
    CoreSlotId.exams,
    CoreSlotId.spocAssignments,
    CoreSlotId.judgeSummaries,
    CoreSlotId.evaluation,
    CoreSlotId.ygdk,
    CoreSlotId.bykcChosen,
    CoreSlotId.cgyyOrders,
    CoreSlotId.signinToday,
  ];

  static const List<CoreSlotId> _homeLocalHydrationSlots = <CoreSlotId>[
    CoreSlotId.scheduleTerms,
    CoreSlotId.scheduleWeeks,
    CoreSlotId.examTerms,
    CoreSlotId.exams,
    CoreSlotId.spocAssignments,
    CoreSlotId.judgeSummaries,
    CoreSlotId.evaluation,
    CoreSlotId.ygdk,
    CoreSlotId.bykcChosen,
    CoreSlotId.cgyyOrders,
    CoreSlotId.signinToday,
    CoreSlotId.campusMetrics,
    CoreSlotId.networkUsage,
  ];

  static const Set<CoreSlotId> _homeTodoSourceSlots = <CoreSlotId>{
    CoreSlotId.spocAssignments,
    CoreSlotId.judgeSummaries,
    CoreSlotId.evaluation,
    CoreSlotId.ygdk,
    CoreSlotId.signinToday,
    CoreSlotId.cgyyOrders,
    CoreSlotId.bykcChosen,
    CoreSlotId.exams,
    CoreSlotId.scheduleWeeks,
  };

  BridgeSessionClient? _client;
  final Duration _dynamicEvictionDuration;
  final DateTime Function() _now;
  final void Function(DynamicResourceKey key)? onDynamicEvicted;
  void Function(CoreSlotId id, Object data)? onCoreDataUpdated;
  Future<void> Function({required bool forceRefresh})? onLoadCourseHub;
  VoidCallback? onBusinessCacheCleared;

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots =
      <CoreSlotId, ResourceSlot<dynamic>>{};
  final Map<DynamicResourceKey, _DynamicSlotEntry> _dynamicSlots =
      <DynamicResourceKey, _DynamicSlotEntry>{};

  int _lastSeenMutationSeq = 0;
  int _accountEpoch = 0;
  int _sessionGeneration = 0;
  String? _accountId;
  YgdkReminderSettings _ygdkReminder = const YgdkReminderSettings();
  AccountScope _accountScope = AccountScope.initial;
  final CourseHubState courseHubState = CourseHubState();
  bool _disposed = false;

  int get lastSeenMutationSeq => _lastSeenMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get sessionGeneration => _sessionGeneration;
  int get activeDynamicSlotCount => _dynamicSlots.length;
  bool get isDisposed => _disposed;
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
    _lastSeenMutationSeq = snapshot.mutationSeq;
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
  Future<void> revalidateHomeOnStartup() async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    await reloadSqliteBackedFromLocalCache(_homeLocalHydrationSlots, true);
    if (_disposed || epoch != _sessionGeneration) return;
    final preferSilentDaily = _lastSeenMutationSeq > 0;
    await Future.wait<void>([
      for (final id in _scopedHomeStartupSlots())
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
  }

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

  /// 前台恢复核对 SQLite `control.mutation_seq`；若 CLI 推进水位则立即重读本地仓储。
  Future<bool> syncMutationSeq() async {
    final client = _client;
    if (_disposed || client == null) return false;
    final epoch = _sessionGeneration;
    final seq = await client.checkMutationSeq();
    if (_disposed ||
        epoch != _sessionGeneration ||
        seq <= _lastSeenMutationSeq) {
      return false;
    }
    _lastSeenMutationSeq = seq;
    await reloadSqliteBackedFromLocalCache();
    return !_disposed && epoch == _sessionGeneration;
  }

  Future<void> reloadSqliteBackedFromLocalCache([
    Iterable<CoreSlotId>? targets,
    bool markStale = false,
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
        _reloadOneLocalSlot(client, id, epoch, markStale: markStale),
    ]);
    if (_disposed || epoch != _sessionGeneration) return;
    final shouldUpdateTodos =
        targets == null ||
        requested.contains(CoreSlotId.homeTodos) ||
        baseIds.any(_homeTodoSourceSlots.contains);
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
  }) async {
    final slot = _coreSlots[id];
    if (slot == null ||
        slot.isDisposed ||
        epoch != _sessionGeneration ||
        id.backing != ResourceBacking.sqliteBacked) {
      return;
    }
    try {
      final data = await client.readLocalCoreSlot(id);
      if (_disposed ||
          epoch != _sessionGeneration ||
          slot.isDisposed ||
          data == null) {
        return;
      }
      final at =
          (data is FeatureResult ? data.evidence?.fetchedAt : null) ?? _now();
      _applyTypedData(id, slot, data, at, stale: markStale);
    } on Object {
      // 本地重读异常不覆盖既有有效视图。
    }
  }

  /// 处理来自 Rust StreamSink 的 `ResourceUpdated` 推送事件。
  Future<void> onResourceUpdated(
    String resource, {
    required int mutationSeq,
    required bool batchFinal,
  }) async {
    if (_disposed) return;
    final epoch = _sessionGeneration;
    if (mutationSeq > _lastSeenMutationSeq) {
      _lastSeenMutationSeq = mutationSeq;
    }
    final affected = _coreSlotsForResource(resource);
    await reloadSqliteBackedFromLocalCache(affected);
    if (_disposed || epoch != _sessionGeneration) return;
    // 关联动态槽位：活跃订阅者立即静默重验，60s 保活中的非活跃槽位标脏以防切回命中旧缓存。
    for (final entry in _dynamicSlots.entries.toList()) {
      if (!_matchesDynamicResource(entry.key, resource)) continue;
      if (entry.value.slot.isVisible) {
        unawaited(
          _loadDynamicEntry(
            entry.key,
            entry.value.slot,
            userInitiated: false,
            forceRefresh: true,
          ),
        );
      } else {
        entry.value.slot.markStale();
      }
    }
  }

  List<CoreSlotId> _scopedHomeStartupSlots() {
    final isGraduate = _accountScope.academic == StudentKind.graduate;
    final isHangzhou = _accountScope.effectiveCampus == CampusArea.hangzhou;
    return <CoreSlotId>[
      for (final id in _homeStartupSlots)
        if (!((isGraduate &&
                (id == CoreSlotId.ygdk || id == CoreSlotId.bykcChosen)) ||
            (isHangzhou && id == CoreSlotId.cgyyOrders)))
          id,
    ];
  }

  Future<void> refreshCoreSlot(
    CoreSlotId id, {
    bool userInitiated = true,
    bool forceRefresh = true,
    bool preferSilentWhenEmpty = false,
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
    final slot = _coreSlots[id]!;
    await _loadCoreSlot(
      id,
      slot,
      client,
      userInitiated: userInitiated,
      forceRefresh: forceRefresh,
      preferSilentWhenEmpty: preferSilentWhenEmpty,
    );
    if (_disposed || epoch != _sessionGeneration) return;
    if (_homeTodoSourceSlots.contains(id) &&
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
    ResourceSlot<dynamic> slot,
    BridgeSessionClient client, {
    required bool userInitiated,
    required bool forceRefresh,
    bool preferSilentWhenEmpty = false,
  }) async {
    Future<void> loadTyped<T>() => (slot as ResourceSlot<T>).load(
      fetcher: (cancel) async =>
          await client.fetchCoreSlot(
                id,
                forceRefresh: forceRefresh,
                cancellation: cancel,
              )
              as T?,
      userInitiated: userInitiated,
      now: _now,
      forceRefresh: forceRefresh,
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
    } else if (slot is ResourceSlot<List<HomeTodo>>) {
      await slot.load(
        fetcher: (cancel) async {
          final fetched = await client.fetchCoreSlot(
            id,
            forceRefresh: forceRefresh,
            cancellation: cancel,
          );
          if (fetched is List<HomeTodo>) return fetched;
          return slot.value.data;
        },
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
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
    if (slot is ResourceSlot<FeatureResult>) {
      await slot.load(
        fetcher: (cancel) async =>
            await client.fetchDynamicSlot(
                  key,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as FeatureResult?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (slot is ResourceSlot<BhpanPage>) {
      await slot.load(
        fetcher: (cancel) async =>
            await client.fetchDynamicSlot(
                  key,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as BhpanPage?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (slot is ResourceSlot<List<LibraryLoan>>) {
      await slot.load(
        fetcher: (cancel) async =>
            await client.fetchDynamicSlot(
                  key,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as List<LibraryLoan>?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
      return;
    }
    if (slot is ResourceSlot<List<PrintDocument>>) {
      await slot.load(
        fetcher: (cancel) async =>
            await client.fetchDynamicSlot(
                  key,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as List<PrintDocument>?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
    }
  }

  void _seedDynamicSlot(ResourceSlot<dynamic> slot, Object data) {
    final at = _now();
    if (slot is ResourceSlot<FeatureResult> && data is FeatureResult) {
      slot.seed(
        data,
        updatedAt: data.evidence?.fetchedAt ?? at,
        stale: true,
        preserveNewer: true,
      );
    } else if (slot is ResourceSlot<BhpanPage> && data is BhpanPage) {
      slot.seed(data, updatedAt: at, stale: true, preserveNewer: true);
    } else if (slot is ResourceSlot<List<LibraryLoan>> &&
        data is List<LibraryLoan>) {
      slot.seed(data, updatedAt: at, stale: true, preserveNewer: true);
    } else if (slot is ResourceSlot<List<PrintDocument>> &&
        data is List<PrintDocument>) {
      slot.seed(data, updatedAt: at, stale: true, preserveNewer: true);
    }
  }

  /// 仅用当前客户端本地槽位与离线日程重算 `homeTodos`，零网络请求。
  Future<void> recomputeHomeTodosLocal() async {
    final client = _client;
    if (_disposed || client == null) return;
    await _recomputeHomeTodos(client, _sessionGeneration);
  }

  /// 写操作完成后按资源域就地重刷活跃的动态槽位，并将保活中的非活跃槽位标脏。
  void invalidateDynamicMatching(String resource) {
    if (_disposed) return;
    for (final entry in _dynamicSlots.entries.toList()) {
      if (!_matchesDynamicResource(entry.key, resource)) continue;
      if (entry.value.slot.isVisible) {
        unawaited(
          _loadDynamicEntry(
            entry.key,
            entry.value.slot,
            userInitiated: false,
            forceRefresh: true,
          ),
        );
      } else {
        entry.value.slot.markStale();
      }
    }
  }

  Future<void> _refreshHomeTodos({
    required bool userInitiated,
    required bool forceRefresh,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    await Future.wait<void>([
      for (final id in const <CoreSlotId>[
        CoreSlotId.spocAssignments,
        CoreSlotId.judgeSummaries,
        CoreSlotId.evaluation,
        CoreSlotId.ygdk,
        CoreSlotId.bykcChosen,
        CoreSlotId.cgyyOrders,
        CoreSlotId.signinToday,
        CoreSlotId.exams,
        CoreSlotId.scheduleWeeks,
      ])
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

  HomeTodoRequest _buildHomeTodoRequest() {
    final snapshots = <FeatureId, FeatureSnapshot>{};
    void put(FeatureId f, SlotState<FeatureResult> state) {
      final res = state.data;
      if (res == null) return;
      snapshots[f] = FeatureSnapshot(
        feature: f,
        status: state.stale
            ? FeatureLoadStatus.stale
            : (res.isEmpty
                  ? FeatureLoadStatus.empty
                  : FeatureLoadStatus.success),
        summary: res.summary,
        overview: res.overview,
        details: res.details,
        resolvedRoute: res.resolvedRoute,
        updatedAt: state.updatedAt ?? res.evidence?.fetchedAt,
        evidence: res.evidence,
        readContext: FeatureReadContext(requestRevision: 0),
      );
    }

    put(FeatureId.spoc, spocAssignments.value);
    put(FeatureId.judge, judgeSummaries.value);
    put(FeatureId.ygdk, ygdk.value);
    put(FeatureId.signin, signinToday.value);
    put(FeatureId.bykc, bykcChosen.value);
    put(FeatureId.cgyy, cgyyOrders.value);
    put(FeatureId.exam, exams.value);

    WeekPresentation? currentWeek;
    final weeksRes = scheduleWeeks.value.data;
    if (weeksRes != null) {
      for (final d in weeksRes.details) {
        final p = d.presentation;
        if (p is WeekPresentation && p.current) {
          currentWeek = p;
          break;
        }
      }
    }
    return HomeTodoRequest(
      snapshots: snapshots,
      now: _now(),
      accountId: _accountId,
      currentWeek: currentWeek,
      currentWeekRoute: weeksRes?.resolvedRoute,
      reminder: _ygdkReminder,
    );
  }

  Future<void> _refreshCourseHub({
    required bool userInitiated,
    required bool forceRefresh,
  }) =>
      onLoadCourseHub?.call(forceRefresh: forceRefresh) ?? Future<void>.value();

  void _rebuildCourseHub() => rebuildCourseHubSnapshot();

  void rebuildCourseHubSnapshot() {
    if (_disposed) return;
    final grad = resolveCourseHubGraduate(
      scope: _accountScope,
      identity: portalIdentity.value.data,
      profile: campusProfile.value.data,
    );
    final term = resolveCourseHubActiveTermCode(
      weeksData: scheduleWeeks.value.data,
      termsData: scheduleTerms.value.data,
      spocData: spocAssignments.value.data,
      gradesData: grades.value.data,
      examsData: exams.value.data,
    );
    final termName = resolveCourseHubActiveTermName(
      code: term,
      termsData: scheduleTerms.value.data,
      spocData: spocAssignments.value.data,
    );
    final weeks = importedSchedule.value.data ?? const <CourseHubWeek>[];
    final spocList = spocCourses.value.data;
    final spocAssign = spocAssignments.value.data;
    final judgeRes = judgeSummaries.value.data;
    final examRes = exams.value.data;
    final gradeRes = grades.value.data;
    if (!courseHubState.courseHubEntered &&
        !courseHub.value.hasData &&
        weeks.isEmpty &&
        spocList == null &&
        spocAssign == null &&
        judgeRes == null &&
        examRes == null &&
        gradeRes == null) {
      return;
    }
    final statuses = <CourseHubSource, CourseHubSourceStatus>{
      CourseHubSource.schedule: courseHubSlotStatus(
        importedSchedule.value,
        notApplicable: grad == true,
        forceLoading: grad == null && courseHubState.identityLoading,
      ),
      CourseHubSource.spocCourses: courseHubSlotStatus(spocCourses.value),
      CourseHubSource.spocAssignments: courseHubSlotStatus(
        spocAssignments.value,
      ),
      CourseHubSource.judgeAssignments: courseHubSlotStatus(
        judgeSummaries.value,
      ),
      CourseHubSource.exams: courseHubSlotStatus(
        exams.value,
        notApplicable: grad == true,
        forceLoading: grad == null && courseHubState.identityLoading,
      ),
      CourseHubSource.grades: courseHubSlotStatus(
        grades.value,
        notApplicable: grad == true,
        forceLoading: grad == null && courseHubState.identityLoading,
      ),
    };
    final overrides = courseHubState.judgeOverridesTerm == term
        ? courseHubState.judgeOverrides
        : const <String>{};
    final snapshot = buildCourseHub(
      termCode: term,
      termName: termName,
      graduate: grad,
      now: _now(),
      schedule: CourseHubScheduleData(
        weeks: weeks,
        overrides: overrides,
        judgeLinksAvailable: courseHubState.judgeLinksAvailable,
      ),
      data: CourseHubSourceData(
        spocCourses: spocList ?? const <SpocCourse>[],
        spocAssignments: spocAssign?.details ?? const <FeatureDetail>[],
        judgeAssignments: judgeRes?.details ?? const <FeatureDetail>[],
        exams: examRes?.details ?? const <FeatureDetail>[],
        grades: gradeRes?.details ?? const <FeatureDetail>[],
        statuses: statuses,
        localTodos: courseHubState.localTodos,
      ),
    );
    courseHub.seed(snapshot, updatedAt: _now(), stale: false);
  }

  void _applyTypedData(
    CoreSlotId id,
    ResourceSlot<dynamic> slot,
    Object data,
    DateTime at, {
    required bool stale,
  }) {
    applyTypedCoreSlotData(id, slot, data, at, stale: stale);
    onCoreDataUpdated?.call(id, data);
  }

  List<CoreSlotId> _coreSlotsForResource(String resource) =>
      coreSlotsForResource(resource);

  bool _matchesDynamicResource(DynamicResourceKey key, String resource) =>
      matchesDynamicResource(key, resource);

  /// 清理可淘汰业务缓存槽位，保留持久化 `user_state`（如导入课表）。
  void clearBusinessSlots() {
    _sessionGeneration++;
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
    for (final entry in _dynamicSlots.values) {
      entry.evictionTimer?.cancel();
      entry.evictionTimer = null;
      entry.slot.dispose();
    }
    _dynamicSlots.clear();
    for (final slot in _coreSlots.values) {
      slot.reset();
    }
    _lastSeenMutationSeq = 0;
    _accountEpoch = 0;
    courseHubState.reset();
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
  }
}
