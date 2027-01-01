import 'dart:async';
import 'models.dart';
import 'school.dart';
import 'export.dart';
import 'sync.dart';

/// 日程文件不属于可丢弃的学校缓存，宿主应单独展示错误并保留文件。
final class AgendaException implements Exception {
  const AgendaException(this.failure);
  final AgendaFailure failure;
  @override
  String toString() => '本机日程操作失败（${failure.name}）';
}

abstract interface class AgendaLocalQueryBackend {
  Future<AgendaQueryResult> queryLocal(AgendaQuery query);
}

/// 生产实现只调用独立 typed Bridge 句柄，不获取网络客户端锁。
/// 写方法的 Future 必须等持久副作用收尾后再完成，不能另留后台写入。
abstract interface class AgendaBackend {
  Future<void> openAccount(String accountId);

  /// 释放当前进程的日程句柄，持久失活由显式账号退出负责。
  Future<void> deactivate();
  Future<AgendaQueryResult> query(AgendaQuery query);
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now);
  Future<AgendaItem?> get(String itemId);
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  );
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now,
  );
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  );
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now);
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key);
  Future<void> clearOverlay(SchoolAgendaKey key, AgendaTime now);
  Future<int> unsyncedCount();
  Future<int> clearLocalData();
  Future<TeachingWeekRule> teachingWeekRule(TeachingWeekInput input);
}

/// 服务的账号代次独立于路线和缓存。关闭同步撤销访问，并等待已交付写入收尾。
/// 排队的旧写入与迟到结果不能流入新账号，挂起读取不阻塞关闭。
final class AgendaService {
  AgendaService(this._backend, {Duration syncDebounce = Duration.zero})
    : _syncDebounce = syncDebounce;

  /// 当前账号操作失败时交给宿主记录，回调不接收业务参数。
  void Function(Object error, StackTrace stack)? onFailure;

  /// 云端同步因认证失败时交给宿主尝试一次恢复；返回 true 表示已恢复并可重做一次。
  Future<bool> Function(
    Object error,
    AgendaSyncAction action,
    void Function() onStart,
  )?
  onRecoverAuth;
  final AgendaBackend _backend;
  final Duration _syncDebounce;
  Timer? _debounceTimer;
  AgendaTime? _debouncedNow;
  bool _pushQueued = false;
  AgendaTime? _queuedPushNow;
  AgendaSyncState _syncState = const AgendaSyncState();
  AgendaSyncState get syncState => _syncState;
  final _syncUpdates = StreamController<AgendaSyncState>.broadcast();
  Stream<AgendaSyncState> get syncUpdates => _syncUpdates.stream;
  Future<void> _syncTail = Future<void>.value();
  int _pendingCountRequest = 0;
  bool get supportsSync => _backend is AgendaSyncBackend;
  bool _syncEnabled = false;
  bool get syncEnabled => _syncEnabled;
  int? get lastSyncedAt =>
      _syncState.lastSyncedAt ?? _syncState.report?.lastSyncedAt;
  int get strayCount => _syncState.report?.strayCount ?? _syncState.strayCount;

  void _setSync(AgendaSyncState state) {
    final nextReport = state.report;
    _syncState = AgendaSyncState(
      report: nextReport,
      running: state.running,
      phase: state.running ? state.phase : null,
      error: state.error,
      localPendingCount:
          state.localPendingCount ?? _syncState.localPendingCount,
      lastSyncedAt:
          nextReport?.lastSyncedAt ??
          state.lastSyncedAt ??
          _syncState.lastSyncedAt,
      strayCount: nextReport?.strayCount ?? state.strayCount,
    );
    if (!_disposed && !_syncUpdates.isClosed) _syncUpdates.add(_syncState);
  }

  void _cancelDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _debouncedNow = null;
  }

  Future<AgendaSyncReport> sync(AgendaSyncAction action, AgendaTime now) =>
      Future.sync(() => prepareSync(action, now)());

  /// 停用本机日程自动同步，取消挂起的防抖与自动推送，保留本机与云端数据。
  Future<void> disableSync() async {
    final backend = _backend;
    if (backend is! AgendaSyncControlBackend) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    final generation = _generation;
    _cancelDebounce();
    _pushQueued = false;
    _queuedPushNow = null;
    await _run(() async {
      await (backend as AgendaSyncControlBackend).disableSync();
      if (generation == _generation && !_disposed) {
        _syncEnabled = false;
        _setSync(
          AgendaSyncState(
            report: _syncState.report,
            localPendingCount: _syncState.localPendingCount,
            lastSyncedAt: _syncState.lastSyncedAt,
            strayCount: _syncState.strayCount,
          ),
        );
      }
    });
  }

  /// 放弃未知状态并从本机重发完整快照。
  Future<AgendaSyncReport> forceRepublish(AgendaTime now) => _runControlSync(
    now,
    (control, onPhase) => control.prepareForceRepublish(now, onPhase: onPhase),
  );

  /// 丢弃已清除本机数据后残留的待核对记录。
  Future<AgendaSyncReport> discardClearedPending(AgendaTime now) =>
      _runControlSync(
        now,
        (control, onPhase) =>
            control.prepareDiscardClearedPending(now, onPhase: onPhase),
      );

  Future<AgendaSyncReport> _runControlSync(
    AgendaTime now,
    AgendaSyncJob Function(
      AgendaSyncControlBackend control,
      void Function(AgendaSyncPhase phase) onPhase,
    )
    prepare,
  ) {
    _cancelDebounce();
    final backend = _backend;
    if (backend is! AgendaSyncBackend || backend is! AgendaSyncControlBackend) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    final generation = _generation;
    void Function(AgendaSyncPhase)? emitPhase;
    AgendaSyncJob prepareWork() => prepare(
      backend as AgendaSyncControlBackend,
      (phase) => emitPhase?.call(phase),
    );
    final initialWork = prepareWork();
    final result = _syncTail.then((_) {
      if (generation != _generation || _disposed) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      return _executeSyncBody(
        backend: backend as AgendaSyncBackend,
        generation: generation,
        action: AgendaSyncAction.push,
        prepareWork: prepareWork,
        initialWork: initialWork,
        setEmitPhase: (fn) => emitPhase = fn,
      );
    });
    _syncTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// 在进入确认和排队之前固定账号代次与后端作用域。
  AgendaSyncJob prepareSync(
    AgendaSyncAction action,
    AgendaTime now, {
    void Function(Object)? onRejected,
  }) {
    _cancelDebounce();
    final backend = _backend;
    if (backend is! AgendaSyncBackend) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    final generation = _generation;
    void Function(AgendaSyncPhase)? emitPhase;
    AgendaSyncJob prepareWork() => backend is AgendaSyncProgressBackend
        ? (backend as AgendaSyncProgressBackend).prepareSyncWithProgress(
            action,
            now,
            onPhase: (phase) => emitPhase?.call(phase),
          )
        : (backend as AgendaSyncBackend).prepareSync(action, now);
    AgendaSyncJob work;
    try {
      work = prepareWork();
    } on Object catch (error) {
      if (action == AgendaSyncAction.createConfirmed &&
          error is AgendaException &&
          error.failure == AgendaFailure.superseded) {
        _setSync(AgendaSyncState(report: _syncState.report, error: error));
      }
      if (generation == _generation && !_disposed) onRejected?.call(error);
      rethrow;
    }
    var started = false;
    return () {
      if (started) {
        return Future.error(const AgendaException(AgendaFailure.superseded));
      }
      started = true;
      final result = _syncTail.then((_) {
        if (generation != _generation || _disposed)
          throw const AgendaException(AgendaFailure.superseded);
        return _executeSyncBody(
          backend: backend as AgendaSyncBackend,
          generation: generation,
          action: action,
          prepareWork: prepareWork,
          initialWork: work,
          setEmitPhase: (fn) => emitPhase = fn,
          onRejected: onRejected,
        );
      });
      _syncTail = result.then<void>((_) {}, onError: (Object _) {});
      return result;
    };
  }

  Future<AgendaSyncReport> _executeSyncBody({
    required AgendaSyncBackend backend,
    required int generation,
    required AgendaSyncAction action,
    required AgendaSyncJob Function() prepareWork,
    required AgendaSyncJob initialWork,
    required void Function(void Function(AgendaSyncPhase)?) setEmitPhase,
    void Function(Object)? onRejected,
  }) => _run(() async {
    var active = true;
    void updatePhase(AgendaSyncPhase next) {
      if (!active || generation != _generation || _disposed) return;
      if (_syncState.running && _syncState.phase == next) return;
      _setSync(
        AgendaSyncState(report: _syncState.report, running: true, phase: next),
      );
    }

    setEmitPhase(updatePhase);
    _setSync(AgendaSyncState(report: _syncState.report, running: true));
    try {
      final report = await _runSyncWithRecovery(
        backend: backend,
        generation: generation,
        action: action,
        prepareWork: prepareWork,
        initialWork: initialWork,
        updatePhase: updatePhase,
      );
      await _refreshSyncPermission(backend, action, generation);
      if (generation != _generation || _disposed) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      _pendingCountRequest++;
      _setSync(
        AgendaSyncState(report: report, localPendingCount: report.pendingCount),
      );
      return report;
    } on Object catch (error) {
      if (generation == _generation && !_disposed) {
        _setSync(AgendaSyncState(report: _syncState.report, error: error));
        onRejected?.call(error);
      }
      rethrow;
    } finally {
      active = false;
      setEmitPhase(null);
    }
  });

  Future<void> _refreshSyncPermission(
    AgendaSyncBackend backend,
    AgendaSyncAction action,
    int generation,
  ) async {
    if (action != AgendaSyncAction.createConfirmed ||
        generation != _generation ||
        _disposed) {
      return;
    }
    final enabled = await backend.syncEnabled();
    if (generation == _generation && !_disposed) _syncEnabled = enabled;
  }

  Future<void> _tryRefreshSyncPermission(
    AgendaSyncBackend backend,
    AgendaSyncAction action,
    int generation,
  ) async {
    // 许可核对失败不能掩盖原云端操作或恢复错误。
    try {
      await _refreshSyncPermission(backend, action, generation);
    } on Object {
      /* 保留原错误。 */
    }
  }

  Future<AgendaSyncReport> _runSyncWithRecovery({
    required AgendaSyncBackend backend,
    required int generation,
    required AgendaSyncAction action,
    required AgendaSyncJob Function() prepareWork,
    required AgendaSyncJob initialWork,
    required void Function(AgendaSyncPhase) updatePhase,
  }) async {
    try {
      return await initialWork();
    } on Object catch (error) {
      final recover = onRecoverAuth;
      if (recover == null || generation != _generation || _disposed) {
        await _tryRefreshSyncPermission(backend, action, generation);
        rethrow;
      }
      final bool recovered;
      try {
        recovered = await recover(
          error,
          action,
          () => updatePhase(AgendaSyncPhase.recovering),
        );
      } on Object {
        await _tryRefreshSyncPermission(backend, action, generation);
        rethrow;
      }
      if (!recovered) {
        await _tryRefreshSyncPermission(backend, action, generation);
        rethrow;
      }
      if (generation != _generation || _disposed) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      updatePhase(AgendaSyncPhase.connecting);
      try {
        final freshWork = prepareWork();
        return await freshWork();
      } on Object {
        await _tryRefreshSyncPermission(backend, action, generation);
        rethrow;
      }
    }
  }

  void externalWrite(AgendaTime now) {
    if (!_disposed && _account != null) _syncAfterWrite(now);
  }

  void _syncAfterWrite(AgendaTime now) {
    if (!supportsSync) return;
    unawaited(
      _refreshLocalPendingCount().then<void>((_) {}, onError: (Object _) {}),
    );
    if (!_syncEnabled) return;
    if (_syncDebounce > Duration.zero) {
      final generation = _generation;
      _debounceTimer?.cancel();
      _debouncedNow = now;
      _debounceTimer = Timer(_syncDebounce, () {
        _debounceTimer = null;
        final scheduledNow = _debouncedNow;
        _debouncedNow = null;
        if (scheduledNow == null ||
            generation != _generation ||
            _disposed ||
            !_syncEnabled) {
          return;
        }
        _enqueueAutoPush(scheduledNow);
      });
      return;
    }
    _enqueueAutoPush(now);
  }

  void _enqueueAutoPush(AgendaTime now) {
    if (_pushQueued) {
      _queuedPushNow = now;
      return;
    }
    _pushQueued = true;
    _queuedPushNow = now;
    final generation = _generation;
    final backend = _backend;
    if (backend is! AgendaSyncBackend) {
      _pushQueued = false;
      _queuedPushNow = null;
      return;
    }
    final next = _syncTail.then((_) async {
      final pushNow = _queuedPushNow ?? now;
      _pushQueued = false;
      _queuedPushNow = null;
      if (generation != _generation || _disposed || !_syncEnabled) return;
      void Function(AgendaSyncPhase)? emitPhase;
      AgendaSyncJob prepareWork() => backend is AgendaSyncProgressBackend
          ? (backend as AgendaSyncProgressBackend).prepareSyncWithProgress(
              AgendaSyncAction.push,
              pushNow,
              onPhase: (phase) => emitPhase?.call(phase),
            )
          : (backend as AgendaSyncBackend).prepareSync(
              AgendaSyncAction.push,
              pushNow,
            );
      final AgendaSyncJob work;
      try {
        work = prepareWork();
      } on Object catch (error) {
        if (generation == _generation && !_disposed) {
          _setSync(AgendaSyncState(report: _syncState.report, error: error));
        }
        return;
      }
      await _executeSyncBody(
        backend: backend as AgendaSyncBackend,
        generation: generation,
        action: AgendaSyncAction.push,
        prepareWork: prepareWork,
        initialWork: work,
        setEmitPhase: (fn) => emitPhase = fn,
      );
    });
    _syncTail = next.then<void>((_) {}, onError: (Object _) {});
    unawaited(next.then<void>((_) {}, onError: (Object _) {}));
  }

  Future<void> _refreshLocalPendingCount() async {
    final generation = _generation;
    final request = ++_pendingCountRequest;
    final count = await _backend.unsyncedCount();
    if (generation != _generation ||
        request != _pendingCountRequest ||
        _disposed)
      return;
    _setSync(
      AgendaSyncState(
        report: _syncState.report,
        running: _syncState.running,
        error: _syncState.error,
        localPendingCount: count,
      ),
    );
  }

  int _generation = 0;
  bool _disposed = false;
  String? _account;
  String? get accountId => _account;
  int get accountGeneration => _generation;
  Future<void> _tail = Future<void>.value();
  Future<void> _ready = Future<void>.value();
  Future<T> _serial<T>(Future<T> Function() action) {
    final next = _tail.then((_) => action());
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> openAccount(String accountId) {
    if (_disposed) {
      return Future.error(const AgendaException(AgendaFailure.inactive));
    }
    final generation = ++_generation;
    _cancelDebounce();
    _pushQueued = false;
    _queuedPushNow = null;
    _syncTail = Future<void>.value();
    _syncEnabled = false;
    _setSync(const AgendaSyncState(localPendingCount: 0));
    _account = accountId;
    final opened = _serial(() async {
      await _backend.deactivate();
      if (generation != _generation || _disposed) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      await _backend.openAccount(accountId);
      final backend = _backend;
      if (backend is AgendaSyncBackend) {
        final enabled = await (backend as AgendaSyncBackend).syncEnabled();
        if (generation != _generation || _disposed)
          throw const AgendaException(AgendaFailure.superseded);
        _syncEnabled = enabled;
        if (backend is AgendaSyncControlBackend) {
          final lastSynced = await (backend as AgendaSyncControlBackend)
              .lastSyncedAt();
          if (generation != _generation || _disposed)
            throw const AgendaException(AgendaFailure.superseded);
          if (lastSynced != null) {
            _setSync(
              AgendaSyncState(
                report: _syncState.report,
                localPendingCount: _syncState.localPendingCount,
                lastSyncedAt: lastSynced,
              ),
            );
          }
        }
        await _refreshLocalPendingCount();
      }
      if (generation != _generation || _disposed) {
        await _backend.deactivate();
        throw const AgendaException(AgendaFailure.superseded);
      }
    });
    _ready = opened;
    // 调用方和后续业务操作均可收到打开错误；避免尚未发起业务操作时产生未处理错误。
    unawaited(opened.then<void>((_) {}, onError: (Object _) {}));
    return opened;
  }

  Future<void> close() {
    _generation++;
    _account = null;
    _syncEnabled = false;
    _cancelDebounce();
    _pushQueued = false;
    _queuedPushNow = null;
    _syncTail = Future<void>.value();
    _setSync(const AgendaSyncState(localPendingCount: 0));
    return _serial(_backend.deactivate);
  }

  void stopAcceptingRequests() {
    _disposed = true;
    _cancelDebounce();
    _pushQueued = false;
    _queuedPushNow = null;
  }

  Future<void> get pendingWrites => _tail;

  Future<void>? _disposal;
  Future<void> dispose() {
    stopAcceptingRequests();
    return _disposal ??= close().then((_) => _syncUpdates.close());
  }

  Future<T> _run<T>(
    Future<T> Function() action, {
    bool write = false,
    Future<bool> Function()? beforeWrite,
    AgendaTime? syncNow,
  }) {
    if (_disposed || _account == null) {
      return Future.error(const AgendaException(AgendaFailure.inactive));
    }
    final generation = _generation;
    // 捕获本次打开，后续 open 不得让旧写入等待排在自身后面的打开。
    final ready = _ready;
    void check() {
      if (generation != _generation || _disposed) {
        throw const AgendaException(AgendaFailure.superseded);
      }
    }

    Future<T> invoke() async {
      try {
        await ready;
        check();
        // 排队期间用户可能已撤销确认或切换服务，在真正交付前核对原授权。
        if (beforeWrite != null) {
          if (!await beforeWrite()) {
            throw const AgendaException(AgendaFailure.superseded);
          }
          check();
        }
        final value = await action();
        check();
        if (syncNow != null) _syncAfterWrite(syncNow);
        return value;
      } on Object catch (error, stack) {
        check();
        try {
          onFailure?.call(error, stack);
        } on Object {
          // 诊断记录失败不能改变已完成的本地操作结果。
        }
        rethrow;
      }
    }

    // 已交付后端的写入先收尾，排队的旧代次写入在交付前拒绝。
    // 读取独立运行，挂起的查询不能阻止关闭。
    return write ? _serial(invoke) : invoke();
  }

  Future<AgendaExportResult> exportIcs(
    AgendaQuery query, {
    bool includeCompleted = false,
    bool deadlinesAsEvents = false,
  }) => _run(() {
    final backend = _backend;
    if (backend is! AgendaExportBackend) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    return (backend as AgendaExportBackend).exportIcs(
      query,
      includeCompleted,
      deadlinesAsEvents: deadlinesAsEvents,
    );
  });
  Future<AgendaQueryResult> query(AgendaQuery query) =>
      _run(() => _backend.query(query));
  Future<AgendaQueryResult> queryLocal(AgendaQuery query) => _run(() {
    final backend = _backend;
    return backend is AgendaLocalQueryBackend
        ? (backend as AgendaLocalQueryBackend).queryLocal(query)
        : backend.query(query);
  });
  Future<AgendaItem> create(
    AgendaDraft draft,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.create(draft, now),
    write: true,
    beforeWrite: beforeWrite,
    syncNow: now,
  );
  Future<AgendaItem?> get(String itemId) => _run(() => _backend.get(itemId));
  Future<String?> editDraft(
    String id,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaDraft draft,
    AgendaTime now,
  ) => _run(
    () {
      final backend = _backend;
      if (backend is! AgendaDraftBackend)
        throw const AgendaException(AgendaFailure.unavailable);
      return (backend as AgendaDraftBackend).editDraft(
        id,
        scope,
        at,
        draft,
        now,
      );
    },
    write: true,
    syncNow: now,
  );
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.edit(itemId, scope, at, content, rrule, now),
    write: true,
    beforeWrite: beforeWrite,
    syncNow: now,
  );
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.delete(itemId, scope, at, now),
    write: true,
    beforeWrite: beforeWrite,
    syncNow: now,
  );
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.complete(itemId, at, completed, now),
    beforeWrite: beforeWrite,
    write: true,
    syncNow: now,
  );
  Future<void> setOverlay(
    AgendaOverlayDraft value,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.setOverlay(value, now),
    write: true,
    beforeWrite: beforeWrite,
    syncNow: now,
  );
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) =>
      _run(() => _backend.overlay(key));
  Future<void> clearOverlay(
    SchoolAgendaKey key,
    AgendaTime now, {
    Future<bool> Function()? beforeWrite,
  }) => _run(
    () => _backend.clearOverlay(key, now),
    write: true,
    beforeWrite: beforeWrite,
    syncNow: now,
  );
  Future<int> unsyncedCount() => _run(_backend.unsyncedCount);
  Future<int> clearLocalData() {
    final generation = _generation;
    _cancelDebounce();
    _pushQueued = false;
    return _run(() async {
      _cancelDebounce();
      _pushQueued = false;
      final count = await _backend.clearLocalData();
      if (generation == _generation && !_disposed) {
        _pendingCountRequest++;
        _setSync(
          AgendaSyncState(
            report: _syncState.report,
            running: _syncState.running,
            error: _syncState.error,
            localPendingCount: 0,
          ),
        );
      }
      return count;
    }, write: true);
  }

  Future<TeachingWeekRule> teachingWeekRule(TeachingWeekInput input) =>
      _run(() => _backend.teachingWeekRule(input));
}
