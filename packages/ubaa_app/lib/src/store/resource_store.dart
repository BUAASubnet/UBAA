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
  bool _disposed = false;

  int get lastSeenMutationSeq => _lastSeenMutationSeq;
  int get accountEpoch => _accountEpoch;
  int get activeDynamicSlotCount => _dynamicSlots.length;
  bool hasDynamicSlot(DynamicResourceKey key) => _dynamicSlots.containsKey(key);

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

  void attachClient(BridgeSessionClient? client) {
    _client = client;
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
    homeTodos.seed(snapshot.homeTodos, updatedAt: at, stale: true);
    if (snapshot.effectiveProfile case final profile?) {
      campusProfile.seed(profile, updatedAt: at, stale: true);
    }
  }

  /// 进入首页后触发 1 次核心首页槽位静默重验（不转圈）。
  Future<void> revalidateHomeOnStartup() async {
    if (_disposed || _client == null) return;
    await Future.wait<void>([
      for (final id in _homeStartupSlots)
        refreshCoreSlot(id, userInitiated: false, forceRefresh: false),
    ]);
    _rebuildCourseHub();
  }

  /// 前台恢复或切 Tab 时仅重验可见且超过 `staleTime` 的槽位。
  Future<void> revalidateStaleVisible() async {
    if (_disposed || _client == null) return;
    final current = _now();
    final tasks = <Future<void>>[];
    for (final entry in _coreSlots.entries) {
      final slot = entry.value;
      if (slot.isVisible && slot.isStale(current)) {
        tasks.add(
          refreshCoreSlot(entry.key, userInitiated: false, forceRefresh: false),
        );
      }
    }
    for (final entry in _dynamicSlots.entries.toList()) {
      if (entry.value.slot.isVisible && entry.value.slot.isStale(current)) {
        tasks.add(
          _loadDynamicEntry(
            entry.key,
            entry.value.slot,
            userInitiated: false,
            forceRefresh: false,
          ),
        );
      }
    }
    if (tasks.isNotEmpty) {
      await Future.wait<void>(tasks);
      _rebuildCourseHub();
    }
  }

  /// 前台恢复核对 SQLite `control.mutation_seq`；若 CLI 推进水位则立即重读本地仓储。
  Future<bool> syncMutationSeq() async {
    final client = _client;
    if (_disposed || client == null) return false;
    final seq = await client.checkMutationSeq();
    if (_disposed || seq <= _lastSeenMutationSeq) return false;
    _lastSeenMutationSeq = seq;
    await reloadSqliteBackedFromLocalCache();
    return true;
  }

  Future<void> reloadSqliteBackedFromLocalCache([
    Iterable<CoreSlotId>? targets,
  ]) async {
    final client = _client;
    if (_disposed || client == null) return;
    final ids = (targets ?? CoreSlotId.values).toList(growable: false);
    await Future.wait<void>([
      for (final id in ids) _reloadOneLocalSlot(client, id),
    ]);
    _rebuildCourseHub();
  }

  Future<void> _reloadOneLocalSlot(
    BridgeSessionClient client,
    CoreSlotId id,
  ) async {
    final slot = _coreSlots[id];
    if (slot == null ||
        slot.isDisposed ||
        id.backing != ResourceBacking.sqliteBacked) {
      return;
    }
    try {
      final data = await client.readLocalCoreSlot(id);
      if (_disposed || slot.isDisposed || data == null) return;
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
    if (mutationSeq > _lastSeenMutationSeq) {
      _lastSeenMutationSeq = mutationSeq;
    }
    final affected = _coreSlotsForResource(resource);
    await reloadSqliteBackedFromLocalCache(affected);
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
    if (client == null) return;
    await Future.wait<void>([
      _loadCoreSlot(
        CoreSlotId.homeTodos,
        _coreSlots[CoreSlotId.homeTodos]!,
        client,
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

  /// 清空全部槽位状态并取消所有动态槽位回收计时器（退出/切号零泄漏）。
  void resetAll() {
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
