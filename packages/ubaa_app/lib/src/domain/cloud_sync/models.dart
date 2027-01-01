import 'package:flutter/foundation.dart';

enum SyncDomain {
  agenda,
  preferences,
  aiMemory,
  aiHistory,
  privatePreferences,
  importedSchedules,
  secretsVault;

  bool get requiresVault => switch (this) {
    SyncDomain.agenda || SyncDomain.preferences => false,
    SyncDomain.aiMemory ||
    SyncDomain.aiHistory ||
    SyncDomain.privatePreferences ||
    SyncDomain.importedSchedules ||
    SyncDomain.secretsVault => true,
  };
}

enum SyncStatus {
  upToDate,
  pending,
  needsCreation,
  locationUnknown,
  unverified,
  failed,
  conflict,
  outcomeUnknown,
}

enum SyncPhase {
  idle,
  connecting,
  locating,
  creatingDirectory,
  downloading,
  uploading,
  verifying,
}

enum SyncEventKind { phase, summary }

@immutable
final class SyncDomainSummary {
  const SyncDomainSummary({
    required this.domain,
    required this.enabled,
    required this.status,
    this.lastSyncedAt,
    this.pendingCount = 0,
    this.strayCount = 0,
  });

  final SyncDomain domain;
  final bool enabled;
  final SyncStatus status;
  final int? lastSyncedAt;
  final int pendingCount;
  final int strayCount;

  SyncDomainSummary copyWith({
    bool? enabled,
    SyncStatus? status,
    int? lastSyncedAt,
    int? pendingCount,
    int? strayCount,
  }) => SyncDomainSummary(
    domain: domain,
    enabled: enabled ?? this.enabled,
    status: status ?? this.status,
    lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
    pendingCount: pendingCount ?? this.pendingCount,
    strayCount: strayCount ?? this.strayCount,
  );
}

@immutable
final class SyncEvent {
  const SyncEvent.phase({
    required SyncDomain domain,
    required SyncPhase this.phase,
  }) : kind = SyncEventKind.phase,
       _domain = domain,
       summary = null;

  const SyncEvent.summary(SyncDomainSummary this.summary)
    : kind = SyncEventKind.summary,
      _domain = null,
      phase = null;

  final SyncEventKind kind;
  final SyncDomain? _domain;
  SyncDomain get domain => summary?.domain ?? _domain!;
  final SyncPhase? phase;
  final SyncDomainSummary? summary;
}

@immutable
final class SyncKvEntry {
  const SyncKvEntry({
    required this.key,
    this.valueJson,
    required this.updatedAt,
    required this.locallyModified,
  });

  final String key;
  final String? valueJson;
  final int updatedAt;
  final bool locallyModified;
}

@immutable
final class CloudSyncPresence {
  const CloudSyncPresence({
    required this.hasAgenda,
    required this.hasPreferences,
    required this.hasEncryptedVault,
    required this.availableDomains,
  });

  final bool hasAgenda;
  final bool hasPreferences;
  final bool hasEncryptedVault;
  final List<SyncDomain> availableDomains;

  bool get hasAnyData =>
      hasAgenda ||
      hasPreferences ||
      hasEncryptedVault ||
      availableDomains.isNotEmpty;
}

@immutable
final class RemoteVaultHead {
  const RemoteVaultHead({
    required this.vaultId,
    required this.keyId,
    required this.version,
  });

  final String vaultId;
  final String keyId;
  final int version;
}

@immutable
final class VaultIdentity {
  const VaultIdentity({
    required this.vaultId,
    required this.keyId,
    required this.version,
  });

  final String vaultId;
  final String keyId;
  final int version;
}

@immutable
final class SecretsSyncOutcome {
  const SecretsSyncOutcome({
    required this.summary,
    required this.secretsToStore,
    required this.keysToDelete,
    this.applyTokenId,
  });

  final SyncDomainSummary summary;
  final Map<String, String> secretsToStore;
  final List<String> keysToDelete;
  final String? applyTokenId;
}

final class CloudSyncError implements Exception {
  const CloudSyncError({
    required this.code,
    required this.message,
    this.retryable = false,
    this.outcomeUnknown = false,
    this.authRequired = false,
    this.vaultIds = const [],
  });

  final String code;
  final String message;
  final bool retryable;
  final bool outcomeUnknown;
  final bool authRequired;
  final List<String> vaultIds;

  @override
  String toString() => 'CloudSyncError($code: $message)';
}

/// 统一同步中心的响应式状态快照。
@immutable
final class CloudSyncSnapshot {
  const CloudSyncSnapshot({
    this.opened = false,
    this.masterEnabled = false,
    this.vaultUnlocked = false,
    this.vaultIdentity,
    this.busy = false,
    this.activePhase = SyncPhase.idle,
    this.domains = const {},
    this.lastError,
    this.detectedCloudPresence,
    this.syncThemeMode = false,
    this.lastSuccessfulSyncAt,
  });

  final bool opened;
  final bool masterEnabled;
  final bool vaultUnlocked;
  final VaultIdentity? vaultIdentity;
  final bool busy;
  final SyncPhase activePhase;
  final Map<SyncDomain, SyncDomainSummary> domains;
  final Object? lastError;
  final CloudSyncPresence? detectedCloudPresence;
  final bool syncThemeMode;
  final int? lastSuccessfulSyncAt;

  CloudSyncSnapshot copyWith({
    bool? opened,
    bool? masterEnabled,
    bool? vaultUnlocked,
    VaultIdentity? vaultIdentity,
    bool clearVaultIdentity = false,
    bool? busy,
    SyncPhase? activePhase,
    Map<SyncDomain, SyncDomainSummary>? domains,
    Object? lastError,
    bool clearLastError = false,
    CloudSyncPresence? detectedCloudPresence,
    bool? syncThemeMode,
    int? lastSuccessfulSyncAt,
  }) => CloudSyncSnapshot(
    opened: opened ?? this.opened,
    masterEnabled: masterEnabled ?? this.masterEnabled,
    vaultUnlocked: vaultUnlocked ?? this.vaultUnlocked,
    vaultIdentity: clearVaultIdentity
        ? null
        : (vaultIdentity ?? this.vaultIdentity),
    busy: busy ?? this.busy,
    activePhase: activePhase ?? this.activePhase,
    domains: domains ?? this.domains,
    lastError: clearLastError ? null : (lastError ?? this.lastError),
    detectedCloudPresence: detectedCloudPresence ?? this.detectedCloudPresence,
    syncThemeMode: syncThemeMode ?? this.syncThemeMode,
    lastSuccessfulSyncAt: lastSuccessfulSyncAt ?? this.lastSuccessfulSyncAt,
  );
}

/// 可注入测试替身的统一同步后端接口。
abstract interface class CloudSyncBackend {
  Future<void> openAccount(String accountId);
  Future<void> deactivate();
  Future<void> clearLocalData();

  Future<bool> masterEnabled();
  Future<void> setMasterEnabled(bool enabled);
  Future<bool> domainEnabled(SyncDomain domain);
  Future<void> setDomainEnabled(SyncDomain domain, bool enabled);
  Future<SyncDomainSummary> domainSummary(SyncDomain domain);
  Future<List<SyncDomainSummary>> allDomainSummaries();
  Future<VaultIdentity?> vaultIdentity();

  Future<SyncKvEntry?> getKv(SyncDomain domain, String key);
  Future<List<SyncKvEntry>> listKv(SyncDomain domain);
  Future<void> setKv(
    SyncDomain domain,
    String key,
    String? valueJson,
    int nowMs,
  );
  Future<void> importLegacyPreferences(Map<String, String> entries, int nowMs);
  Future<void> recordSecretChanged(String key, bool present, int nowMs);
  Future<void> clearPending(SyncDomain domain);
  Future<void> confirmSecretsApplied(String tokenId);

  Stream<SyncEvent> subscribeEvents();

  Future<CloudSyncPresence> detectPresence();
  Future<List<RemoteVaultHead>> discoverVaults();
  Future<String> initVault(String passphrase, int nowMs);
  Future<String> unlockVault(String passphrase, {String? vaultId});
  Future<int> changePassphrase(String rvkBase64, String newPassphrase);
  Future<String> resetVault(String newPassphrase, int nowMs);
  String generateRecoveryPassphrase();

  Future<SyncDomainSummary> syncPreferences({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<SyncDomainSummary> syncPrivatePreferences({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<SyncDomainSummary> syncImportedSchedules({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<SecretsSyncOutcome> syncSecretsVault({
    required String rvkBase64,
    required Map<String, String> localSecrets,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<SyncDomainSummary> syncAiMemories({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<SyncDomainSummary> syncAiHistory({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  });
  Future<int> fetchAiConversationChunks({
    required String rvkBase64,
    required String conversationId,
  });
}
