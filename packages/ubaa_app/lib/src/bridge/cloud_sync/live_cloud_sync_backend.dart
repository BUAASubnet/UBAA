import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

/// 生产环境统一同步 Bridge 适配器，封装 `BridgeSyncStore` 与 `BridgeClient` 云同步方法。
final class LiveCloudSyncBackend implements CloudSyncBackend {
  LiveCloudSyncBackend({
    required String configDir,
    required BridgeClient Function() client,
    BridgeClient? Function()? boundClient,
    Future<BridgeAiHistory?> Function()? openAiHistory,
  }) : _configDir = configDir,
       _client = client,
       _boundClient = boundClient,
       _openAiHistory = openAiHistory;

  final String _configDir;
  final BridgeClient Function() _client;
  final BridgeClient? Function()? _boundClient;
  Future<BridgeAiHistory?> Function()? _openAiHistory;

  BridgeSyncStore? _handle;
  BridgeSyncStore? _unscopedHandle;
  String? _account;
  bool _opened = false;
  int _opening = 0;

  void attachAiHistoryOpener(Future<BridgeAiHistory?> Function()? opener) {
    _openAiHistory = opener;
  }

  BridgeSyncStore get _store => _opened && _handle != null
      ? _handle!
      : (throw const CloudSyncError(code: 'inactive', message: '同步存储未激活'));

  Future<T> _call<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on BridgeCloudSyncError catch (error, stack) {
      Error.throwWithStackTrace(_mapError(error), stack);
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(
        CloudSyncError(
          code: error.code.name,
          message: error.message,
          retryable: error.retryable,
          outcomeUnknown: error.code == BridgeErrorCode.outcomeUnknown,
          authRequired: error.code == BridgeErrorCode.authenticationRequired,
        ),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        const CloudSyncError(code: 'internal_error', message: '同步组件内部错误'),
        stack,
      );
    }
  }

  @override
  Future<void> openAccount(String accountId) => _call(() async {
    _closeSync();
    final opening = _opening;
    final opened = await BridgeSyncStore.open(
      configDir: _configDir,
      accountId: accountId,
    );
    final BridgeSyncStore handle;
    try {
      if (opening != _opening) {
        throw const CloudSyncError(code: 'superseded', message: '账号状态已变化');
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
        throw const CloudSyncError(code: 'superseded', message: '账号状态已变化');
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

  void bindClient(BridgeClient client) {
    _opening++;
    final previous = _handle;
    final unscoped = _unscopedHandle;
    if (previous == null || unscoped == null) return;
    final rebound = unscoped.bindClient(client: client);
    _handle = rebound;
    if (!identical(previous, unscoped) && !identical(previous, rebound)) {
      previous.dispose();
    }
  }

  Future<bool> deactivateAndClose({String? expectedAccountId}) async {
    _opening++;
    _opened = false;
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
      _disposeHandles(handle, unscoped);
    }
    return deactivated;
  }

  void _disposeHandles(BridgeSyncStore? handle, BridgeSyncStore? unscoped) {
    try {
      handle?.dispose();
    } finally {
      if (unscoped != null && !identical(unscoped, handle)) {
        unscoped.dispose();
      }
    }
  }

  void _closeSync() {
    _opening++;
    _opened = false;
    final handle = _handle;
    final unscoped = _unscopedHandle;
    _handle = null;
    _unscopedHandle = null;
    _account = null;
    _disposeHandles(handle, unscoped);
  }

  @override
  Future<void> deactivate() async => _closeSync();

  @override
  Future<void> clearLocalData() => _call(() => _store.clearLocalData());

  @override
  Future<bool> masterEnabled() => _call(() => _store.masterEnabled());

  @override
  Future<void> setMasterEnabled(bool enabled) =>
      _call(() => _store.setMasterEnabled(enabled: enabled));

  @override
  Future<bool> domainEnabled(SyncDomain domain) =>
      _call(() => _store.domainEnabled(domain: _toBridgeDomain(domain)));

  @override
  Future<void> setDomainEnabled(SyncDomain domain, bool enabled) => _call(
    () => _store.setDomainEnabled(
      domain: _toBridgeDomain(domain),
      enabled: enabled,
    ),
  );

  @override
  Future<SyncDomainSummary> domainSummary(SyncDomain domain) => _call(
    () async => _fromSummary(
      await _store.domainSummary(domain: _toBridgeDomain(domain)),
    ),
  );

  @override
  Future<List<SyncDomainSummary>> allDomainSummaries() => _call(
    () async => [
      for (final s in await _store.allDomainSummaries()) _fromSummary(s),
    ],
  );

  @override
  Future<VaultIdentity?> vaultIdentity() => _call(() async {
    final id = await _store.vaultIdentity();
    if (id == null) return null;
    return VaultIdentity(
      vaultId: id.vaultId,
      keyId: id.keyId,
      version: id.version.toInt(),
    );
  });

  @override
  Future<SyncKvEntry?> getKv(SyncDomain domain, String key) => _call(() async {
    final entry = await _store.getKv(domain: _toBridgeDomain(domain), key: key);
    if (entry == null) return null;
    return _fromKv(entry);
  });

  @override
  Future<List<SyncKvEntry>> listKv(SyncDomain domain) => _call(
    () async => [
      for (final entry in await _store.listKv(domain: _toBridgeDomain(domain)))
        _fromKv(entry),
    ],
  );

  @override
  Future<void> setKv(
    SyncDomain domain,
    String key,
    String? valueJson,
    int nowMs,
  ) => _call(
    () => _store.setKv(
      domain: _toBridgeDomain(domain),
      key: key,
      valueJson: valueJson,
      nowMs: nowMs,
    ),
  );

  @override
  Future<void> importLegacyPreferences(
    Map<String, String> entries,
    int nowMs,
  ) => _call(
    () => _store.importLegacyPreferences(entries: entries, nowMs: nowMs),
  );

  @override
  Future<void> recordSecretChanged(String key, bool present, int nowMs) =>
      _call(
        () => _store.recordSecretChanged(
          key: key,
          present: present,
          nowMs: nowMs,
        ),
      );

  @override
  Future<void> clearPending(SyncDomain domain) =>
      _call(() => _store.clearPending(domain: _toBridgeDomain(domain)));

  @override
  Future<void> confirmSecretsApplied(String tokenId) =>
      _call(() => _store.confirmSecretsApplied(tokenId: tokenId));

  @override
  Stream<SyncEvent> subscribeEvents() =>
      _store.subscribeEvents().map(_fromEvent);

  @override
  Future<CloudSyncPresence> detectPresence() => _call(() async {
    final p = await _client().cloudSyncDetectPresence();
    return CloudSyncPresence(
      hasAgenda: p.hasAgenda,
      hasPreferences: p.hasPreferences,
      hasEncryptedVault: p.hasEncryptedVault,
      availableDomains: [
        for (final d in p.availableDomains) _fromBridgeDomain(d),
      ],
    );
  });

  @override
  Future<List<RemoteVaultHead>> discoverVaults() => _call(
    () async => [
      for (final head in await _client().cloudSyncDiscoverVaults())
        RemoteVaultHead(
          vaultId: head.vaultId,
          keyId: head.keyId,
          version: head.version.toInt(),
        ),
    ],
  );

  @override
  Future<String> initVault(String passphrase, int nowMs) => _call(
    () => _client().cloudSyncInitVault(
      store: _store,
      passphrase: passphrase,
      nowMs: nowMs,
    ),
  );

  @override
  Future<String> unlockVault(String passphrase, {String? vaultId}) => _call(
    () => _client().cloudSyncUnlockVault(
      store: _store,
      passphrase: passphrase,
      vaultId: vaultId,
    ),
  );

  @override
  Future<int> changePassphrase(String rvkBase64, String newPassphrase) => _call(
    () async => (await _client().cloudSyncChangePassphrase(
      store: _store,
      rvkBase64: rvkBase64,
      newPassphrase: newPassphrase,
    )).toInt(),
  );

  @override
  Future<String> resetVault(String newPassphrase, int nowMs) => _call(
    () => _client().cloudSyncResetVault(
      store: _store,
      newPassphrase: newPassphrase,
      nowMs: nowMs,
    ),
  );

  @override
  String generateRecoveryPassphrase() => cloudSyncGenerateRecoveryPassphrase();

  @override
  Future<SyncDomainSummary> syncPreferences({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(
    () async => _fromSummary(
      await _client().cloudSyncPreferences(
        store: _store,
        push: push,
        forceRepublish: forceRepublish,
        nowMs: nowMs,
      ),
    ),
  );

  @override
  Future<SyncDomainSummary> syncPrivatePreferences({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(
    () async => _fromSummary(
      await _client().cloudSyncPrivatePreferences(
        store: _store,
        rvkBase64: rvkBase64,
        push: push,
        forceRepublish: forceRepublish,
        nowMs: nowMs,
      ),
    ),
  );

  @override
  Future<SyncDomainSummary> syncImportedSchedules({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(
    () async => _fromSummary(
      await _client().cloudSyncImportedSchedules(
        store: _store,
        rvkBase64: rvkBase64,
        push: push,
        forceRepublish: forceRepublish,
        nowMs: nowMs,
      ),
    ),
  );

  @override
  Future<SecretsSyncOutcome> syncSecretsVault({
    required String rvkBase64,
    required Map<String, String> localSecrets,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(() async {
    final outcome = await _client().cloudSyncSecretsVault(
      store: _store,
      rvkBase64: rvkBase64,
      localSecrets: localSecrets,
      push: push,
      forceRepublish: forceRepublish,
      nowMs: nowMs,
    );
    return SecretsSyncOutcome(
      summary: _fromSummary(outcome.summary),
      secretsToStore: Map<String, String>.unmodifiable(outcome.secretsToStore),
      keysToDelete: List<String>.unmodifiable(outcome.keysToDelete),
      applyTokenId: outcome.applyTokenId,
    );
  });

  Future<BridgeAiHistory> _requireHistory() async {
    final opener = _openAiHistory;
    final history = opener == null ? null : await opener();
    if (history == null) {
      throw const CloudSyncError(
        code: 'ai_history_unavailable',
        message: '助手历史库尚未就绪',
      );
    }
    return history;
  }

  @override
  Future<SyncDomainSummary> syncAiMemories({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(() async {
    final history = await _requireHistory();
    return _fromSummary(
      await _client().cloudSyncAiMemories(
        store: _store,
        history: history,
        rvkBase64: rvkBase64,
        push: push,
        forceRepublish: forceRepublish,
        nowMs: nowMs,
      ),
    );
  });

  @override
  Future<SyncDomainSummary> syncAiHistory({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _call(() async {
    final history = await _requireHistory();
    return _fromSummary(
      await _client().cloudSyncAiHistory(
        store: _store,
        history: history,
        rvkBase64: rvkBase64,
        push: push,
        forceRepublish: forceRepublish,
        nowMs: nowMs,
      ),
    );
  });

  @override
  Future<int> fetchAiConversationChunks({
    required String rvkBase64,
    required String conversationId,
  }) => _call(() async {
    final history = await _requireHistory();
    return _client().cloudSyncFetchAiConversationChunks(
      store: _store,
      history: history,
      rvkBase64: rvkBase64,
      conversationId: conversationId,
    );
  });
}

BridgeSyncDomain _toBridgeDomain(SyncDomain d) => switch (d) {
  SyncDomain.agenda => BridgeSyncDomain.agenda,
  SyncDomain.preferences => BridgeSyncDomain.preferences,
  SyncDomain.aiMemory => BridgeSyncDomain.aiMemory,
  SyncDomain.aiHistory => BridgeSyncDomain.aiHistory,
  SyncDomain.privatePreferences => BridgeSyncDomain.privatePreferences,
  SyncDomain.importedSchedules => BridgeSyncDomain.importedSchedules,
  SyncDomain.secretsVault => BridgeSyncDomain.secretsVault,
};

SyncDomain _fromBridgeDomain(BridgeSyncDomain d) => switch (d) {
  BridgeSyncDomain.agenda => SyncDomain.agenda,
  BridgeSyncDomain.preferences => SyncDomain.preferences,
  BridgeSyncDomain.aiMemory => SyncDomain.aiMemory,
  BridgeSyncDomain.aiHistory => SyncDomain.aiHistory,
  BridgeSyncDomain.privatePreferences => SyncDomain.privatePreferences,
  BridgeSyncDomain.importedSchedules => SyncDomain.importedSchedules,
  BridgeSyncDomain.secretsVault => SyncDomain.secretsVault,
};

SyncStatus _fromBridgeStatus(BridgeSyncStatus s) => switch (s) {
  BridgeSyncStatus.upToDate => SyncStatus.upToDate,
  BridgeSyncStatus.pending => SyncStatus.pending,
  BridgeSyncStatus.needsCreation => SyncStatus.needsCreation,
  BridgeSyncStatus.locationUnknown => SyncStatus.locationUnknown,
  BridgeSyncStatus.unverified => SyncStatus.unverified,
  BridgeSyncStatus.failed => SyncStatus.failed,
  BridgeSyncStatus.conflict => SyncStatus.conflict,
  BridgeSyncStatus.outcomeUnknown => SyncStatus.outcomeUnknown,
};

SyncPhase _fromBridgePhase(BridgeSyncPhase p) => switch (p) {
  BridgeSyncPhase.idle => SyncPhase.idle,
  BridgeSyncPhase.connecting => SyncPhase.connecting,
  BridgeSyncPhase.locating => SyncPhase.locating,
  BridgeSyncPhase.creatingDirectory => SyncPhase.creatingDirectory,
  BridgeSyncPhase.downloading => SyncPhase.downloading,
  BridgeSyncPhase.uploading => SyncPhase.uploading,
  BridgeSyncPhase.verifying => SyncPhase.verifying,
};

SyncDomainSummary _fromSummary(BridgeSyncDomainSummary s) => SyncDomainSummary(
  domain: _fromBridgeDomain(s.domain),
  enabled: s.enabled,
  status: _fromBridgeStatus(s.status),
  lastSyncedAt: s.lastSyncedAt?.toInt(),
  pendingCount: s.pendingCount,
  strayCount: s.strayCount,
);

SyncKvEntry _fromKv(BridgeSyncKvEntry e) => SyncKvEntry(
  key: e.key,
  valueJson: e.valueJson,
  updatedAt: e.updatedAt.toInt(),
  locallyModified: e.locallyModified,
);

SyncEvent _fromEvent(BridgeSyncEvent e) => switch (e.kind) {
  BridgeSyncEventKind.phase => SyncEvent.phase(
    domain: _fromBridgeDomain(e.domain),
    phase: _fromBridgePhase(e.phase ?? BridgeSyncPhase.idle),
  ),
  BridgeSyncEventKind.summary => SyncEvent.summary(_fromSummary(e.summary!)),
};

CloudSyncError _mapError(BridgeCloudSyncError e) => CloudSyncError(
  code: e.code,
  message: e.message,
  retryable: e.retryable,
  outcomeUnknown: e.outcomeUnknown,
  authRequired: e.authRequired,
  vaultIds: List<String>.unmodifiable(e.vaultIds),
);
