import 'dart:async';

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
        AgendaSyncProgressBackend {
  LiveAgendaBackend({
    required String configDir,
    required BridgeClient Function() client,
    BridgeClient? Function()? boundClient,
  }) : _configDir = configDir,
       _client = client,
       _boundClient = boundClient;

  final String _configDir;
  final BridgeClient Function() _client;
  final BridgeClient? Function()? _boundClient;
  BridgeAgendaStore? _handle;
  BridgeAgendaSyncService? _syncHandle;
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
  Future<void> openAccount(String accountId) => _call(() async {
    close();
    final opening = _opening;
    final opened = await BridgeAgendaStore.open(
      configDir: _configDir,
      accountId: accountId,
    );
    final bound = _boundClient?.call();
    final BridgeAgendaStore handle;
    if (bound != null) {
      handle = opened.bindClient(client: bound);
      opened.dispose();
    } else {
      handle = opened;
    }
    try {
      if (opening != _opening) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      await handle.activate();
      if (opening != _opening) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      _handle = handle;
      _account = accountId;
      _opened = true;
    } on Object {
      handle.dispose();
      rethrow;
    }
  });

  void bindClient(BridgeClient client) {
    _opening++;
    final handle = _handle;
    if (handle == null) return;
    final rebound = handle.bindClient(client: client);
    _handle = rebound;
    _syncHandle?.dispose();
    _syncHandle = null;
    handle.dispose();
  }

  void close() {
    _opening++;
    _opened = false;
    _syncHandle?.dispose();
    _syncHandle = null;
    _handle?.dispose();
    _handle = null;
    _account = null;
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
      var polling = true;
      Timer? pollTimer;
      try {
        scope = confirmed ? _client().captureAgendaSyncScope() : null;
        if (onPhase != null) {
          onPhase(AgendaSyncPhase.connecting);
          pollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) {
            if (!polling || !identical(store, _handle)) return;
            try {
              final current = handle.phase();
              if (current != rust.AgendaSyncPhase.idle) {
                onPhase(_mapSyncPhase(current));
              }
            } on Object {
              polling = false;
            }
          });
        }
        final report = confirmed
            ? await _client().createAgendaSyncConfirmed(
                service: handle,
                now: toAgendaTime(now),
                scope: scope!,
              )
            : await _client().syncAgenda(
                service: handle,
                action: switch (action) {
                  AgendaSyncAction.pull => rust.AgendaSyncAction.pull,
                  AgendaSyncAction.push => rust.AgendaSyncAction.push,
                  AgendaSyncAction.createConfirmed =>
                    rust.AgendaSyncAction.createConfirmed,
                },
                now: toAgendaTime(now),
              );
        return AgendaSyncReport(
          status: _mapSyncStatus(report.status),
          pendingCount: report.pendingCount,
          changedCount: report.changedCount,
        );
      } on BridgeAgendaSyncError catch (error) {
        _throwSyncError(error);
      } finally {
        polling = false;
        pollTimer?.cancel();
        scope?.dispose();
      }
    });
  }

  Future<BridgeAgendaSyncService> _openSyncHandle(
    BridgeAgendaStore store,
  ) async {
    if (_syncHandle case final handle?) return handle;
    final opened = await BridgeAgendaSyncService.open(
      agenda: store,
      configDir: _configDir,
    );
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
    bool includeCompleted,
  ) => _call(() async {
    final options = BridgeAgendaExportOptions(
      query: toAgendaQuery(query),
      includeCompleted: includeCompleted,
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
