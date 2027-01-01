import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show AgendaSyncAction, AgendaSyncPhase, AgendaSyncStatus;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    hide
        AgendaEditScope,
        AgendaSyncAction,
        AgendaSyncPhase,
        AgendaSyncStatus,
        SchoolAgendaKey;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../support/mapping.dart' show bridgeMapError;
import 'models.dart';
import 'school.dart';

/// 基于 v105 `BridgeClient` + `BridgeAgendaStore` 的日程读写与云盘同步后端。
final class LiveAgendaBackend
    implements
        AgendaBackend,
        AgendaLocalQueryBackend,
        AgendaExportBackend,
        AgendaDraftBackend,
        AgendaSyncBackend,
        AgendaSyncProgressBackend,
        AgendaSyncControlBackend {
  LiveAgendaBackend({
    required String configDir,
    required BridgeClient Function() client,
    BridgeClient? Function()? boundClient,
    @visibleForTesting
    Future<BridgeAgendaStore> Function({
          required String configDir,
          required String accountId,
        })
        openAgendaStore =
        BridgeAgendaStore.open,
    @visibleForTesting
    Future<BridgeAgendaSyncService> Function({
          required BridgeAgendaStore agenda,
        })
        openSyncService =
        BridgeAgendaSyncService.open,
  }) : _configDir = configDir,
       _client = client,
       _boundClient = boundClient,
       _openAgendaStore = openAgendaStore,
       _openSyncService = openSyncService;

  final String _configDir;
  final BridgeClient Function() _client;
  final BridgeClient? Function()? _boundClient;
  final Future<BridgeAgendaStore> Function({
    required String configDir,
    required String accountId,
  })
  _openAgendaStore;
  final Future<BridgeAgendaSyncService> Function({
    required BridgeAgendaStore agenda,
  })
  _openSyncService;
  BridgeAgendaStore? _handle;
  BridgeAgendaStore? _unscopedHandle;
  BridgeAgendaSyncService? _syncHandle;
  final Set<StreamSubscription<rust.AgendaSyncPhase>> _phaseSubscriptions = {};
  Future<void>? _pendingOpen;
  String? _account;
  bool _opened = false;
  int _opening = 0;

  BridgeAgendaStore? get openStore => _opened ? _handle : null;
  String? get openAccountId => _opened ? _account : null;

  BridgeAgendaStore get _store => _opened && _handle != null
      ? _handle!
      : (throw const AgendaException(AgendaFailure.inactive));

  Future<T> _call<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on BridgeAgendaError catch (e, stack) {
      Error.throwWithStackTrace(
        AgendaException(_mapAgendaFailure(e.failure)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        const AgendaException(AgendaFailure.unavailable),
        stack,
      );
    }
  }

  @override
  Future<bool> syncEnabled() => _call(() => _store.syncEnabled());

  @override
  Future<void> disableSync() => _call(() => _store.disableSync());

  @override
  Future<int?> lastSyncedAt() =>
      _call(() async => (await _store.lastSyncedAt())?.toInt());

  @override
  Future<void> openAccount(String accountId) {
    final future = _openAccount(accountId);
    _pendingOpen = future;
    return future.whenComplete(() {
      if (identical(_pendingOpen, future)) _pendingOpen = null;
    });
  }

  void _disposeHandles(BridgeAgendaStore? handle, BridgeAgendaStore? unscoped) {
    try {
      handle?.dispose();
    } finally {
      if (unscoped != null && !identical(unscoped, handle)) {
        unscoped.dispose();
      }
    }
  }

  Future<void> _openAccount(String accountId) => _call(() async {
    close();
    final opening = _opening;
    final opened = await _openAgendaStore(
      configDir: _configDir,
      accountId: accountId,
    );
    final BridgeAgendaStore handle;
    try {
      if (opening != _opening) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      final bound = _boundClient?.call();
      handle = bound != null ? opened.bindClient(client: bound) : opened;
    } on Object {
      opened.dispose();
      rethrow;
    }
    try {
      await handle.activate();
      if (opening != _opening) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      _unscopedHandle = opened;
      _handle = handle;
      _account = accountId;
      _opened = true;
    } on Object {
      _disposeHandles(handle, opened);
      rethrow;
    }
  });

  void _cancelPhaseSubscriptions() {
    if (_phaseSubscriptions.isEmpty) return;
    final active = List.of(_phaseSubscriptions);
    _phaseSubscriptions.clear();
    for (final subscription in active) {
      unawaited(subscription.cancel());
    }
  }

  void bindClient(BridgeClient client) {
    _opening++;
    final previous = _handle;
    final unscoped = _unscopedHandle;
    if (previous == null || unscoped == null) return;
    final rebound = unscoped.bindClient(client: client);
    _handle = rebound;
    _cancelPhaseSubscriptions();
    _syncHandle?.dispose();
    _syncHandle = null;
    if (!identical(previous, unscoped) && !identical(previous, rebound)) {
      previous.dispose();
    }
  }

  /// 失活并关闭当前已打开的原生日程句柄。
  /// 退出流程已先核验快照并撤销账号代次，使用同连接的未绑定句柄失活，避免 Superseded 或双开 SQLite。
  Future<bool> deactivateAndClose({String? expectedAccountId}) async {
    _opening++;
    final pending = _pendingOpen;
    if (pending != null) {
      try {
        await pending;
      } on Object {
        // 正在打开的句柄已因 _opening 递增而被中止并释放。
      }
    }
    _opened = false;
    _cancelPhaseSubscriptions();
    _syncHandle?.dispose();
    _syncHandle = null;
    final handle = _handle;
    final unscoped = _unscopedHandle;
    final account = _account;
    _handle = null;
    _unscopedHandle = null;
    _account = null;
    final target = unscoped ?? handle;
    if (target == null) return false;
    var deactivated = false;
    try {
      if (expectedAccountId == null || account == expectedAccountId) {
        await _call(() => target.deactivate());
        deactivated = true;
      }
    } finally {
      try {
        await _call(() => target.close());
      } on Object {
        // 尽力关闭底层连接，继续释放原生句柄。
      }
      _disposeHandles(handle, unscoped);
    }
    return deactivated;
  }

  void close() {
    _opening++;
    _opened = false;
    _cancelPhaseSubscriptions();
    _syncHandle?.dispose();
    _syncHandle = null;
    final handle = _handle;
    final unscoped = _unscopedHandle;
    _handle = null;
    _unscopedHandle = null;
    _account = null;
    _disposeHandles(handle, unscoped);
  }

  @override
  Future<void> deactivate() async => close();

  @override
  AgendaSyncJob prepareSync(AgendaSyncAction action, AgendaTime now) =>
      prepareSyncWithProgress(action, now);

  @override
  AgendaSyncJob prepareSyncWithProgress(
    AgendaSyncAction action,
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  }) {
    final confirmed = action == AgendaSyncAction.createConfirmed;
    final confirmedStore = _handle;
    return () => _call(() async {
      if (confirmed && !identical(confirmedStore, _handle)) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      final store = _store;
      final handle = await _openSyncHandle(store);
      BridgeAgendaSyncScope? scope;
      try {
        scope = confirmed ? _client().captureAgendaSyncScope() : null;
        return await _runWithPhaseStream(
          store: store,
          handle: handle,
          onPhase: onPhase,
          invoke: () => confirmed
              ? _client().createAgendaSyncConfirmed(
                  service: handle,
                  now: toAgendaTime(now),
                  scope: scope!,
                )
              : _client().syncAgenda(
                  service: handle,
                  action: switch (action) {
                    AgendaSyncAction.pull => rust.AgendaSyncAction.pull,
                    AgendaSyncAction.push => rust.AgendaSyncAction.push,
                    AgendaSyncAction.createConfirmed =>
                      rust.AgendaSyncAction.createConfirmed,
                  },
                  now: toAgendaTime(now),
                ),
        );
      } finally {
        scope?.dispose();
      }
    });
  }

  @override
  AgendaSyncJob prepareForceRepublish(
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  }) =>
      () => _call(() async {
        final store = _store;
        final handle = await _openSyncHandle(store);
        return _runWithPhaseStream(
          store: store,
          handle: handle,
          onPhase: onPhase,
          invoke: () => _client().agendaSyncForceRepublish(
            service: handle,
            now: toAgendaTime(now),
          ),
        );
      });

  @override
  AgendaSyncJob prepareDiscardClearedPending(
    AgendaTime now, {
    void Function(AgendaSyncPhase phase)? onPhase,
  }) =>
      () => _call(() async {
        final store = _store;
        final handle = await _openSyncHandle(store);
        return _runWithPhaseStream(
          store: store,
          handle: handle,
          onPhase: onPhase,
          invoke: () => _client().agendaSyncDiscardClearedPending(
            service: handle,
            now: toAgendaTime(now),
          ),
        );
      });

  Future<AgendaSyncReport> _runWithPhaseStream({
    required BridgeAgendaStore store,
    required BridgeAgendaSyncService handle,
    required void Function(AgendaSyncPhase phase)? onPhase,
    required Future<BridgeAgendaSyncReport> Function() invoke,
  }) async {
    StreamSubscription<rust.AgendaSyncPhase>? subscription;
    var active = true;
    try {
      if (onPhase != null) {
        onPhase(AgendaSyncPhase.connecting);
        subscription = handle.subscribePhase().listen(
          (current) {
            if (!active || !identical(store, _handle)) return;
            if (current != rust.AgendaSyncPhase.idle) {
              onPhase(_mapSyncPhase(current));
            }
          },
          onError: (Object _) {
            active = false;
          },
          cancelOnError: true,
        );
        _phaseSubscriptions.add(subscription);
      }
      final report = await invoke();
      return _mapSyncReport(report);
    } on BridgeAgendaSyncError catch (error) {
      _throwSyncError(error);
    } finally {
      active = false;
      if (subscription != null) {
        _phaseSubscriptions.remove(subscription);
        await subscription.cancel();
      }
    }
  }

  Future<BridgeAgendaSyncService> _openSyncHandle(
    BridgeAgendaStore store,
  ) async {
    if (_syncHandle case final handle?) return handle;
    final opened = await _openSyncService(agenda: store);
    if (!identical(store, _handle)) {
      opened.dispose();
      throw const AgendaException(AgendaFailure.superseded);
    }
    if (_syncHandle case final handle?) {
      opened.dispose();
      return handle;
    }
    return _syncHandle = opened;
  }

  @override
  Future<AgendaQueryResult> queryLocal(AgendaQuery query) => _call(() async {
    final value = await _store.query(query: toAgendaQuery(query));
    return fromAgendaQueryResult(value);
  });

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) => _call(() async {
    final value = await _store.query(
      query: toAgendaQuery(query),
      client: _client(),
    );
    return fromAgendaQueryResult(value);
  });

  @override
  Future<AgendaExportResult> exportIcs(
    AgendaQuery query,
    bool includeCompleted, {
    bool deadlinesAsEvents = false,
  }) => _call(() async {
    final options = BridgeAgendaExportOptions(
      query: toAgendaQuery(query),
      includeCompleted: includeCompleted,
      deadlinesAsEvents: deadlinesAsEvents,
    );
    final value = await _store.exportIcs(
      options: options,
      client: query.term.trim().isEmpty ? null : _client(),
    );
    return AgendaExportResult(
      ics: value.ics,
      exportedCount: value.exportedCount,
      skippedUnknownTimeCount: value.skippedUnknownTimeCount,
    );
  });

  @override
  Future<AgendaItem> create(AgendaDraft draft, AgendaTime now) => _call(
    () async => fromAgendaItem(
      await _store.create(draft: toAgendaDraft(draft), now: toAgendaTime(now)),
    ),
  );

  @override
  Future<AgendaItem?> get(String itemId) => _call(() async {
    final v = await _store.get_(itemId: itemId);
    return v == null ? null : fromAgendaItem(v);
  });

  @override
  Future<String?> editDraft(
    String id,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaDraft draft,
    AgendaTime now,
  ) => _call(
    () => _store.editDraft(
      itemId: id,
      scope: toAgendaEditScope(scope),
      at: at == null ? null : toAgendaTime(at),
      draft: toAgendaDraft(draft),
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<String?> edit(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaContent content,
    String? rrule,
    AgendaTime now,
  ) => _call(
    () => _store.editDraft(
      itemId: itemId,
      scope: toAgendaEditScope(scope),
      at: at == null ? null : toAgendaTime(at),
      draft: BridgeAgendaDraft(
        content: toAgendaContent(content),
        rrule: rrule,
        exdates: const [],
      ),
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<void> delete(
    String itemId,
    AgendaEditScope scope,
    AgendaTime? at,
    AgendaTime now,
  ) => _call(
    () => _store.delete(
      itemId: itemId,
      scope: toAgendaEditScope(scope),
      at: at == null ? null : toAgendaTime(at),
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) => _call(
    () => _store.complete(
      itemId: itemId,
      at: at == null ? null : toAgendaTime(at),
      completed: completed,
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) => _call(
    () => _store.setOverlay(
      key: toSchoolAgendaKey(value.key),
      draft: toAgendaOverlayDraft(value),
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) => _call(() async {
    final v = await _store.overlay(key: toSchoolAgendaKey(key));
    return v == null ? null : fromAgendaOverlay(v);
  });

  @override
  Future<void> clearOverlay(SchoolAgendaKey key, AgendaTime now) => _call(
    () => _store.setOverlay(
      key: toSchoolAgendaKey(key),
      draft: null,
      now: toAgendaTime(now),
    ),
  );

  @override
  Future<int> unsyncedCount() => _call(() => _store.unsyncedCount());

  @override
  Future<int> clearLocalData() => _call(() => _store.clearLocalData());

  @override
  Future<TeachingWeekRule> teachingWeekRule(TeachingWeekInput input) => _call(
    () async => fromTeachingWeekRule(
      await agendaTeachingWeekRule(input: toTeachingWeekInput(input)),
    ),
  );
}

Never _throwSyncError(BridgeAgendaSyncError error) {
  if (error.local case final local?) {
    throw AgendaException(_mapAgendaFailure(local));
  }
  if (error.remote case final remote?) {
    throw UbaaErrorMapper.fromException(bridgeMapError(remote));
  }
  throw const AgendaException(AgendaFailure.unavailable);
}

AgendaFailure _mapAgendaFailure(CacheError f) => switch (f) {
  CacheError.unavailable => AgendaFailure.unavailable,
  CacheError.invalidInput => AgendaFailure.invalidInput,
  CacheError.corrupt => AgendaFailure.corrupt,
  CacheError.unsupportedVersion => AgendaFailure.unsupportedVersion,
  CacheError.inactive => AgendaFailure.inactive,
  CacheError.superseded => AgendaFailure.superseded,
  CacheError.capacity => AgendaFailure.capacity,
  CacheError.busy => AgendaFailure.busy,
};

AgendaSyncPhase _mapSyncPhase(rust.AgendaSyncPhase p) => switch (p) {
  rust.AgendaSyncPhase.idle => AgendaSyncPhase.idle,
  rust.AgendaSyncPhase.connecting => AgendaSyncPhase.connecting,
  rust.AgendaSyncPhase.locating => AgendaSyncPhase.locating,
  rust.AgendaSyncPhase.creatingDirectory => AgendaSyncPhase.creatingDirectory,
  rust.AgendaSyncPhase.downloading => AgendaSyncPhase.downloading,
  rust.AgendaSyncPhase.uploading => AgendaSyncPhase.uploading,
  rust.AgendaSyncPhase.verifying => AgendaSyncPhase.verifying,
};

AgendaSyncReport _mapSyncReport(BridgeAgendaSyncReport report) =>
    AgendaSyncReport(
      status: _mapSyncStatus(report.status),
      pendingCount: report.pendingCount,
      changedCount: report.changedCount,
      lastSyncedAt: report.lastSyncedAt?.toInt(),
      strayCount: report.strayCount,
    );

AgendaSyncStatus _mapSyncStatus(rust.AgendaSyncStatus s) => switch (s) {
  rust.AgendaSyncStatus.upToDate => AgendaSyncStatus.upToDate,
  rust.AgendaSyncStatus.pending => AgendaSyncStatus.pending,
  rust.AgendaSyncStatus.needsCreation => AgendaSyncStatus.needsCreation,
  rust.AgendaSyncStatus.locationUnknown => AgendaSyncStatus.locationUnknown,
  rust.AgendaSyncStatus.unverified => AgendaSyncStatus.unverified,
  rust.AgendaSyncStatus.outcomeUnknown => AgendaSyncStatus.outcomeUnknown,
  rust.AgendaSyncStatus.failed => AgendaSyncStatus.failed,
  rust.AgendaSyncStatus.conflict => AgendaSyncStatus.conflict,
};
