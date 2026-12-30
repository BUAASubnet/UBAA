import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:ubaa_app/domain.dart';

import '../bridge/bridge_adapter.dart';
import '../controller/error_mapper.dart';
import 'resource_keys.dart';
import 'resource_slot.dart';
import 'resource_store_helpers.dart';

/// 追踪首页待办来源的加载进度，合并同一轮事件并丢弃过期投影。
final class HomeTodoCoordinator {
  HomeTodoCoordinator(
    this._coreSlots, {
    required DateTime Function() now,
    required String? Function() accountId,
    required AccountScope Function() accountScope,
    Week? Function()? bootstrapCurrentWeek,
    required ({BridgeSessionClient? client, int generation, bool disposed})
    Function()
    session,
    required Future<void> Function(
      CoreSlotId, {
      required bool userInitiated,
      required bool forceRefresh,
    })
    refreshCoreSlot,
  }) : _now = now,
       _accountId = accountId,
       _accountScope = accountScope,
       _bootstrapCurrentWeek = bootstrapCurrentWeek,
       _session = session,
       _refreshCoreSlot = refreshCoreSlot;

  final Map<CoreSlotId, ResourceSlot<dynamic>> _coreSlots;
  final DateTime Function() _now;
  final String? Function() _accountId;
  final AccountScope Function() _accountScope;
  final Week? Function()? _bootstrapCurrentWeek;
  final ({BridgeSessionClient? client, int generation, bool disposed})
  Function()
  _session;
  final Future<void> Function(
    CoreSlotId, {
    required bool userInitiated,
    required bool forceRefresh,
  })
  _refreshCoreSlot;

  final _readiness = ValueNotifier(HomeTodosReadiness.waiting);
  AgendaService? _agendaService;
  AgendaFailure? _agendaOpenFailure;
  int _loadsInFlight = 0;
  int _localHydrationsInFlight = 0;
  Completer<void>? _localHydrationSettled;
  int _projectionInput = 0;
  Future<void>? _queuedProjection;
  bool _homeVisible = false;
  YgdkReminderSettings _ygdkReminder = const YgdkReminderSettings();
  List<AgendaSource> _bootstrapSources = const <AgendaSource>[];
  DateTime? _bootstrapEmptyAt;

  ResourceSlot<List<HomeTodo>> get _homeTodos =>
      _coreSlots[CoreSlotId.homeTodos]! as ResourceSlot<List<HomeTodo>>;

  ValueListenable<HomeTodosReadiness> get readiness => _readiness;
  AgendaService? get agendaService => _agendaService;

  // 只有当前账号的打开操作结束后宿主才回报结果。未回报与打开失败要分开。
  set agendaService(AgendaService? service) => setAgendaService(service);

  void setAgendaService(AgendaService? service, {AgendaFailure? failure}) {
    invalidateInputs();
    _agendaService = service;
    _agendaOpenFailure = service == null
        ? (failure ?? AgendaFailure.inactive)
        : null;
  }

  bool get _needsAgendaStore =>
      _agendaService == null && _session().client?.agendaBackend != null;

  bool get isHomeVisible => _homeVisible;
  void setHomeVisible(bool visible) => _homeVisible = visible;
  void setReminderSettings(YgdkReminderSettings settings) {
    _ygdkReminder = settings;
  }

  void invalidateInputs() => _projectionInput++;

  /// 标记一轮本地 SQLite 槽位回填开始，阻止期间的外部重算用半回填状态覆盖已有待办。
  void beginLocalHydration() {
    _localHydrationsInFlight++;
    _localHydrationSettled ??= Completer<void>();
  }

  /// 本轮本地 SQLite 槽位全部同步提交完成后放行等待中的重算。
  void endLocalHydration() {
    if (_localHydrationsInFlight == 0) return;
    _localHydrationsInFlight--;
    if (_localHydrationsInFlight == 0) {
      final done = _localHydrationSettled;
      _localHydrationSettled = null;
      if (done != null && !done.isCompleted) done.complete();
    }
  }

  bool _isCurrent(int epoch) {
    final session = _session();
    return !session.disposed && session.generation == epoch;
  }

  void seedFromBootstrap(BootstrapData snapshot, DateTime at) {
    _bootstrapSources = const <AgendaSource>[];
    _bootstrapEmptyAt = null;
    if (snapshot.homeOverlayFailure case final failure?) {
      _homeTodos.recordFailure(agendaOverlayIssue(failure));
      updateReadiness();
    } else if (snapshot.homeTodos.isNotEmpty) {
      _homeTodos.seed(snapshot.homeTodos, updatedAt: at, stale: false);
      _readiness.value = HomeTodosReadiness.cached;
    } else if (snapshot.homeSources.isNotEmpty) {
      _bootstrapSources = snapshot.homeSources;
      _bootstrapEmptyAt = at;
      if (_hasConfirmedBootstrapEmptyTodos()) {
        _homeTodos.seed(const <HomeTodo>[], updatedAt: at, stale: false);
        _readiness.value = HomeTodosReadiness.cached;
      }
    }
  }

  bool _hasConfirmedBootstrapEmptyTodos() {
    if (_bootstrapEmptyAt == null || _bootstrapSources.isEmpty) return false;
    final required = _requiredBootstrapFeatures(_accountScope());
    if (required.isEmpty) return false;
    if (required.contains(AgendaFeature.ygdk) &&
        _bootstrapCurrentWeek?.call() == null &&
        !_coreSlots[CoreSlotId.scheduleWeeks]!.value.hasData) {
      return false;
    }
    final byFeature = <AgendaFeature, AgendaSource>{
      for (final source in _bootstrapSources) source.feature: source,
    };
    for (final feature in required) {
      final source = byFeature[feature];
      if (source == null || !_isBootstrapSourceObservedComplete(source)) {
        return false;
      }
    }
    return true;
  }

  static bool _isBootstrapSourceObservedComplete(AgendaSource source) =>
      source.observations.isNotEmpty &&
      source.missingScopes.isEmpty &&
      source.unprojectableCount == 0 &&
      source.observations.every(
        (obs) =>
            obs.completeness == AgendaCompleteness.complete &&
            obs.lastAttemptSucceeded,
      );

  static Set<AgendaFeature> _requiredBootstrapFeatures(AccountScope scope) => {
    for (final id in filterSlotsForAccountScope(kHomeTodoSourceSlots, scope))
      switch (id) {
        CoreSlotId.spocAssignments => AgendaFeature.spoc,
        CoreSlotId.judgeSummaries => AgendaFeature.judge,
        CoreSlotId.ygdk => AgendaFeature.ygdk,
        CoreSlotId.signinToday => AgendaFeature.signin,
        CoreSlotId.cgyyOrders => AgendaFeature.cgyy,
        CoreSlotId.bykcChosen => AgendaFeature.bykc,
        CoreSlotId.exams => AgendaFeature.exam,
        _ => null,
      },
  }.nonNulls.toSet();

  Future<void> recomputeLocal() async {
    final (:client, :generation, :disposed) = _session();
    if (disposed || client == null) return;
    await recompute(client, generation);
  }

  Future<void> refreshHomeTodos({
    required bool userInitiated,
    required bool forceRefresh,
  }) => trackHomeLoad((client, epoch) async {
    await Future.wait<void>([
      for (final id in filterSlotsForAccountScope(
        kHomeTodoSourceSlots,
        _accountScope(),
      ))
        _refreshCoreSlot(
          id,
          userInitiated: userInitiated,
          forceRefresh: forceRefresh,
        ),
    ]);
    if (!_isCurrent(epoch)) return;
    await recompute(client, epoch, allowDirectCoreSlotFetch: true);
  });

  Future<void> trackHomeLoad(
    Future<void> Function(BridgeSessionClient client, int epoch) load,
  ) async {
    final (:client, :generation, :disposed) = _session();
    if (disposed || client == null) return;
    _loadsInFlight++;
    _readiness.value = switch (_readiness.value) {
      HomeTodosReadiness.cached ||
      HomeTodosReadiness.settled => HomeTodosReadiness.cached,
      HomeTodosReadiness.failed ||
      HomeTodosReadiness.waiting => HomeTodosReadiness.waiting,
    };
    try {
      await load(client, generation);
    } finally {
      if (_isCurrent(generation)) {
        _loadsInFlight--;
        if (_loadsInFlight == 0) updateReadiness();
      }
    }
  }

  void updateReadiness() {
    final confirmedBootstrapEmpty =
        _homeTodos.value.issue == null && _hasConfirmedBootstrapEmptyTodos();
    void applyBootstrapEmpty() {
      if (!_homeTodos.value.hasData) {
        _homeTodos.seed(
          const <HomeTodo>[],
          updatedAt: _bootstrapEmptyAt!,
          stale: false,
        );
      }
      _readiness.value = HomeTodosReadiness.cached;
    }

    // 缓存中的待办（含已确认的空待办快照）可以继续显示，但新的学校数据不能替代本机日程核对。
    if (_needsAgendaStore &&
        (_homeTodos.value.data?.isNotEmpty == true ||
            confirmedBootstrapEmpty)) {
      if (confirmedBootstrapEmpty) {
        applyBootstrapEmpty();
      } else {
        _readiness.value = HomeTodosReadiness.cached;
      }
      return;
    }
    final next = homeReadinessFromSlots(
      _coreSlots,
      _accountScope(),
      _homeTodos.value,
    );
    if (next == HomeTodosReadiness.settled) {
      _bootstrapSources = const <AgendaSource>[];
      _bootstrapEmptyAt = null;
      _readiness.value = next;
      return;
    }
    if (confirmedBootstrapEmpty) {
      applyBootstrapEmpty();
      return;
    }
    _readiness.value = next;
  }

  Future<void> queueProjection(BridgeSessionClient client, int epoch) =>
      _queuedProjection ??= Future<void>.microtask(() async {
        if (!_isCurrent(epoch)) return;
        _queuedProjection = null;
        await recompute(client, epoch);
      });

  Future<void> recompute(
    BridgeSessionClient client,
    int epoch, {
    bool allowDirectCoreSlotFetch = false,
  }) async {
    final input = ++_projectionInput;
    bool isCurrent() => _isCurrent(epoch) && input == _projectionInput;
    while (_localHydrationsInFlight > 0) {
      final barrier = _localHydrationSettled;
      if (barrier == null) break;
      await barrier.future;
      if (!isCurrent()) return;
    }
    if (_needsAgendaStore) {
      if (_agendaOpenFailure != null && _homeTodos.value.issue == null) {
        _homeTodos.recordFailure(agendaOverlayIssue(_agendaOpenFailure!));
      }
      if (_loadsInFlight == 0) updateReadiness();
      return;
    }
    final request = buildHomeTodoRequestFromSlots(
      _coreSlots,
      now: _now(),
      accountId: _accountId(),
      accountScope: _accountScope(),
      reminder: _ygdkReminder,
      fallbackCurrentWeek: _bootstrapCurrentWeek?.call(),
    );
    try {
      final projection = await client.projectHomeTodos(request: request);
      if (!isCurrent()) return;
      if (projection?.overlayFailure case final failure?) {
        _homeTodos.recordFailure(agendaOverlayIssue(failure));
      } else if (projection != null) {
        _bootstrapSources = const <AgendaSource>[];
        _bootstrapEmptyAt = null;
        final previous = _homeTodos.value;
        final at = homeObservationTime(_coreSlots, _accountScope());
        _homeTodos.seed(
          projection.todos,
          updatedAt: at ?? previous.updatedAt ?? _now(),
        );
      } else {
        final fallback = allowDirectCoreSlotFetch
            ? await client.fetchCoreSlot(
                CoreSlotId.homeTodos,
                forceRefresh: true,
              )
            : await client.readLocalCoreSlot(CoreSlotId.homeTodos);
        if (!isCurrent()) return;
        if (fallback is List<HomeTodo>) {
          _bootstrapSources = const <AgendaSource>[];
          _bootstrapEmptyAt = null;
          _homeTodos.seed(
            fallback,
            updatedAt: _homeTodos.value.updatedAt ?? _now(),
          );
        }
      }
    } on Object catch (error) {
      if (!isCurrent()) return;
      _homeTodos.recordFailure(UbaaErrorMapper.fromObject(error));
    }
    if (_loadsInFlight == 0) updateReadiness();
  }

  void reset() {
    _clearPending();
    _bootstrapSources = const <AgendaSource>[];
    _bootstrapEmptyAt = null;
    _readiness.value = HomeTodosReadiness.waiting;
  }

  void _clearPending() {
    _queuedProjection = null;
    invalidateInputs();
    _loadsInFlight = 0;
    _localHydrationsInFlight = 0;
    final done = _localHydrationSettled;
    _localHydrationSettled = null;
    if (done != null && !done.isCompleted) done.complete();
  }

  void dispose() {
    _clearPending();
    _readiness.dispose();
  }
}
