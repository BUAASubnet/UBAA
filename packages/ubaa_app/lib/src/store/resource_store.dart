import 'dart:async';

import 'package:clock/clock.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../presentation/course_hub.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';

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
    CoreSlotId.scheduleToday,
    CoreSlotId.scheduleWeek,
    CoreSlotId.spocAssignments,
    CoreSlotId.judgeSummaries,
    CoreSlotId.evaluation,
    CoreSlotId.ygdk,
    CoreSlotId.signinToday,
  ];

  static const Set<CoreSlotId> _homeTodoSourceSlots = <CoreSlotId>{
    CoreSlotId.spocAssignments,
    CoreSlotId.judgeSummaries,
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

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots =
      <CoreSlotId, ResourceSlot<dynamic>>{};
  final Map<DynamicResourceKey, _DynamicSlotEntry> _dynamicSlots =
      <DynamicResourceKey, _DynamicSlotEntry>{};

  int _lastSeenMutationSeq = 0;
  int _accountEpoch = 0;
  int _sessionGeneration = 0;
  String? _accountId;
  YgdkReminderSettings _ygdkReminder = const YgdkReminderSettings();
  bool _disposed = false;

  int get lastSeenMutationSeq => _lastSeenMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get sessionGeneration => _sessionGeneration;
  int get activeDynamicSlotCount => _dynamicSlots.length;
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
  ResourceSlot<List<CourseHubWeek>> get importedSchedule =>
      _core<List<CourseHubWeek>>(CoreSlotId.importedSchedule);

  ResourceSlot<T> _core<T>(CoreSlotId id) => _coreSlots[id]! as ResourceSlot<T>;

  ResourceSlot<dynamic> coreSlot(CoreSlotId id) => _coreSlots[id]!;

  ResourceSlot<dynamic> _createCoreSlot(CoreSlotId id) {
    final stale = id.staleTime;
    final backing = id.backing;
    return switch (id) {
      CoreSlotId.homeTodos => ResourceSlot<List<HomeTodo>>(
        staleTime: stale,
        backing: backing,
      ),
      CoreSlotId.courseHub => ResourceSlot<CourseHubSnapshot>(
        staleTime: stale,
        backing: backing,
      ),
      CoreSlotId.campusProfile => ResourceSlot<UserSummary>(
        staleTime: stale,
        backing: backing,
      ),
      CoreSlotId.campusMetrics => ResourceSlot<CampusMetrics>(
        staleTime: stale,
        backing: backing,
      ),
      CoreSlotId.importedSchedule => ResourceSlot<List<CourseHubWeek>>(
        staleTime: stale,
        backing: backing,
      ),
      CoreSlotId.scheduleToday ||
      CoreSlotId.scheduleWeek ||
      CoreSlotId.scheduleWeeks ||
      CoreSlotId.scheduleTerms ||
      CoreSlotId.spocAssignments ||
      CoreSlotId.judgeSummaries ||
      CoreSlotId.evaluation ||
      CoreSlotId.ygdk ||
      CoreSlotId.bykcChosen ||
      CoreSlotId.cgyyOrders ||
      CoreSlotId.signinToday ||
      CoreSlotId.exams ||
      CoreSlotId.grades => ResourceSlot<FeatureResult>(
        staleTime: stale,
        backing: backing,
      ),
    };
  }

  /// 获取或创建引用计数动态槽位；若处于 60s 回收倒计时则立即取消回收。
  ResourceSlot<T> dynamicSlot<T>(DynamicResourceKey key) {
    final existing = _dynamicSlots[key];
    if (existing != null) {
      existing.evictionTimer?.cancel();
      existing.evictionTimer = null;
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
    scheduleToday.seed(snapshot.todaySchedule, updatedAt: at, stale: true);
    if (snapshot.weekSchedule case final week?) {
      scheduleWeek.seed(week, updatedAt: at, stale: true);
    }
    homeTodos.seed(snapshot.homeTodos, updatedAt: _now(), stale: false);
    if (snapshot.effectiveProfile case final profile?) {
      campusProfile.seed(profile, updatedAt: at, stale: true);
    }
  }

  /// 进入首页后触发 1 次核心首页槽位静默重验（不转圈）。
  Future<void> revalidateHomeOnStartup() async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    await Future.wait<void>([
      for (final id in _homeStartupSlots)
        refreshCoreSlot(id, userInitiated: false, forceRefresh: false),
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
  ]) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    final requested = (targets ?? CoreSlotId.values).toList(growable: false);
    final baseIds = requested
        .where((id) => id != CoreSlotId.homeTodos && id != CoreSlotId.courseHub)
        .toList(growable: false);
    await Future.wait<void>([
      for (final id in baseIds) _reloadOneLocalSlot(client, id, epoch),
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
    int epoch,
  ) async {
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
      final at = _now();
      _applyTypedData(id, slot, data, at, stale: false);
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
    // 若关联动态槽位当前有活跃订阅者，也标记过期并静默重验。
    for (final entry in _dynamicSlots.entries.toList()) {
      if (_matchesDynamicResource(entry.key, resource) &&
          entry.value.slot.isVisible) {
        unawaited(
          _loadDynamicEntry(
            entry.key,
            entry.value.slot,
            userInitiated: false,
            forceRefresh: true,
          ),
        );
      }
    }
  }

  Future<void> refreshCoreSlot(
    CoreSlotId id, {
    bool userInitiated = true,
    bool forceRefresh = true,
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
    );
    if (_disposed || epoch != _sessionGeneration) return;
    if (_homeTodoSourceSlots.contains(id) &&
        (homeTodos.value.hasData || homeTodos.isVisible)) {
      await _recomputeHomeTodos(client, epoch);
      if (_disposed || epoch != _sessionGeneration) return;
    }
    if (id == CoreSlotId.spocAssignments ||
        id == CoreSlotId.judgeSummaries ||
        id == CoreSlotId.exams ||
        id == CoreSlotId.grades ||
        id == CoreSlotId.importedSchedule ||
        id == CoreSlotId.scheduleWeeks) {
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
  }) {
    if (slot is ResourceSlot<FeatureResult>) {
      return slot.load(
        fetcher: (cancel) async =>
            await client.fetchCoreSlot(
                  id,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as FeatureResult?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
    }
    if (slot is ResourceSlot<UserSummary>) {
      return slot.load(
        fetcher: (cancel) async =>
            await client.fetchCoreSlot(
                  id,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as UserSummary?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
    }
    if (slot is ResourceSlot<CampusMetrics>) {
      return slot.load(
        fetcher: (cancel) async =>
            await client.fetchCoreSlot(
                  id,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as CampusMetrics?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
    }
    if (slot is ResourceSlot<List<CourseHubWeek>>) {
      return slot.load(
        fetcher: (cancel) async =>
            await client.fetchCoreSlot(
                  id,
                  forceRefresh: forceRefresh,
                  cancellation: cancel,
                )
                as List<CourseHubWeek>?,
        userInitiated: userInitiated,
        now: _now,
        forceRefresh: forceRefresh,
      );
    }
    if (slot is ResourceSlot<List<HomeTodo>>) {
      return slot.load(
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
    return Future<void>.value();
  }

  Future<void> _loadDynamicEntry(
    DynamicResourceKey key,
    ResourceSlot<dynamic> slot, {
    required bool userInitiated,
    required bool forceRefresh,
  }) {
    final client = _client;
    if (_disposed || client == null) return Future<void>.value();
    if (slot is ResourceSlot<FeatureResult>) {
      return slot.load(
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
    }
    if (slot is ResourceSlot<BhpanPage>) {
      return slot.load(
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
    }
    if (slot is ResourceSlot<List<LibraryLoan>>) {
      return slot.load(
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
    }
    if (slot is ResourceSlot<List<PrintDocument>>) {
      return slot.load(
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
    return Future<void>.value();
  }

  Future<void> _refreshHomeTodos({
    required bool userInitiated,
    required bool forceRefresh,
  }) async {
    final client = _client;
    if (_disposed || client == null) return;
    final epoch = _sessionGeneration;
    await Future.wait<void>([
      refreshCoreSlot(
        CoreSlotId.spocAssignments,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.judgeSummaries,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.evaluation,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.signinToday,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.cgyyOrders,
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
  }) async {
    await Future.wait<void>([
      refreshCoreSlot(
        CoreSlotId.importedSchedule,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.spocAssignments,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.judgeSummaries,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.exams,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
      refreshCoreSlot(
        CoreSlotId.grades,
        userInitiated: userInitiated,
        forceRefresh: forceRefresh,
      ),
    ]);
    _rebuildCourseHub();
  }

  void _rebuildCourseHub() {
    if (_disposed) return;
    final weeks = importedSchedule.value.data ?? const <CourseHubWeek>[];
    final spoc = spocAssignments.value.data;
    final judge = judgeSummaries.value.data;
    final examRes = exams.value.data;
    final gradeRes = grades.value.data;
    if (weeks.isEmpty &&
        spoc == null &&
        judge == null &&
        examRes == null &&
        gradeRes == null) {
      return;
    }
    final snapshot = buildCourseHub(
      graduate: null,
      now: _now(),
      schedule: CourseHubScheduleData(weeks: weeks),
      data: CourseHubSourceData(
        spocAssignments: spoc?.details ?? const [],
        judgeAssignments: judge?.details ?? const [],
        exams: examRes?.details ?? const [],
        grades: gradeRes?.details ?? const [],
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
    switch (id) {
      case CoreSlotId.homeTodos:
        (slot as ResourceSlot<List<HomeTodo>>).seed(
          data as List<HomeTodo>,
          updatedAt: at,
          stale: stale,
        );
      case CoreSlotId.courseHub:
        (slot as ResourceSlot<CourseHubSnapshot>).seed(
          data as CourseHubSnapshot,
          updatedAt: at,
          stale: stale,
        );
      case CoreSlotId.campusProfile:
        (slot as ResourceSlot<UserSummary>).seed(
          data as UserSummary,
          updatedAt: at,
          stale: stale,
        );
      case CoreSlotId.campusMetrics:
        (slot as ResourceSlot<CampusMetrics>).seed(
          data as CampusMetrics,
          updatedAt: at,
          stale: stale,
        );
      case CoreSlotId.importedSchedule:
        (slot as ResourceSlot<List<CourseHubWeek>>).seed(
          data as List<CourseHubWeek>,
          updatedAt: at,
          stale: stale,
        );
      case CoreSlotId.scheduleToday:
      case CoreSlotId.scheduleWeek:
      case CoreSlotId.scheduleWeeks:
      case CoreSlotId.scheduleTerms:
      case CoreSlotId.spocAssignments:
      case CoreSlotId.judgeSummaries:
      case CoreSlotId.evaluation:
      case CoreSlotId.ygdk:
      case CoreSlotId.bykcChosen:
      case CoreSlotId.cgyyOrders:
      case CoreSlotId.signinToday:
      case CoreSlotId.exams:
      case CoreSlotId.grades:
        (slot as ResourceSlot<FeatureResult>).seed(
          data as FeatureResult,
          updatedAt: at,
          stale: stale,
        );
    }
  }

  List<CoreSlotId> _coreSlotsForResource(String resource) => switch (resource) {
    'spoc' => const [CoreSlotId.spocAssignments, CoreSlotId.homeTodos],
    'judge' => const [CoreSlotId.judgeSummaries, CoreSlotId.homeTodos],
    'evaluation' => const [CoreSlotId.evaluation, CoreSlotId.homeTodos],
    'schedule_import' => const [
      CoreSlotId.importedSchedule,
      CoreSlotId.scheduleWeek,
      CoreSlotId.scheduleToday,
    ],
    'ygdk' => const [CoreSlotId.ygdk, CoreSlotId.homeTodos],
    'bykc' => const [CoreSlotId.bykcChosen],
    'cgyy' ||
    'hangzhou_cgyy' => const [CoreSlotId.cgyyOrders, CoreSlotId.homeTodos],
    'signin' => const [CoreSlotId.signinToday],
    _ => const <CoreSlotId>[],
  };

  bool _matchesDynamicResource(DynamicResourceKey key, String resource) =>
      switch (key) {
        CgyyDayKey() ||
        CgyyOrderDetailKey() ||
        CgyyOrdersKey() => resource == 'cgyy' || resource == 'hangzhou_cgyy',
        LibbookLibrariesKey() ||
        LibbookAreasKey() ||
        LibbookAreaDetailKey() ||
        LibbookSeatsKey() ||
        LibbookBookingsKey() => resource == 'libbook',
        BhpanDirKey() => resource == 'bhpan',
        BykcCoursesKey() || BykcCourseDetailKey() => resource == 'bykc',
        LibraryLoansKey() => resource == 'library_loans',
        CloudPrintKey() => resource == 'cloud_print',
        SpocDetailKey() => resource == 'spoc',
        JudgeDetailKey() => resource == 'judge',
        YgdkRecordsKey() => resource == 'ygdk',
        ScheduleWeekKey() ||
        ScheduleWeeksKey() => resource == 'schedule_import',
        ClassroomsKey() || ExamArrangementKey() || GradesTermKey() => false,
      };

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
