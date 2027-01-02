import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/services/cloud_sync.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/app/profile.dart';
import 'package:ubaa_app/src/ui/features/home/shortcuts.dart'
    show uiDefaultHomeState;
import 'package:ubaa_app/ui.dart';

class _FakeCloudSyncBackend implements CloudSyncBackend {
  @override
  Future<void> resetSyncMetadata() async {}
  @override
  Future<void> disableSync() => setMasterEnabled(false);
  bool master = false;
  final Map<SyncDomain, bool> enabled = {
    for (final d in SyncDomain.values) d: false,
  };
  final Map<SyncDomain, SyncDomainSummary> summaries = {
    for (final d in SyncDomain.values)
      d: SyncDomainSummary(
        domain: d,
        enabled: false,
        status: SyncStatus.upToDate,
      ),
  };
  VaultIdentity? vault;
  final Map<(SyncDomain, String), SyncKvEntry> kv = {};
  final _events = StreamController<SyncEvent>.broadcast();

  CloudSyncPresence presence = const CloudSyncPresence(
    hasAgenda: false,
    hasPreferences: false,
    hasEncryptedVault: false,
    availableDomains: [],
  );
  List<RemoteVaultHead> remoteVaults = [];
  int initVaultCalls = 0;
  int unlockCalls = 0;
  String? lastUnlockVaultId;
  int resetCalls = 0;
  int basicOnlyCount = 0;
  final pushedDomains = <SyncDomain>[];
  final forceRepublished = <SyncDomain>[];
  int pullCalls = 0;
  CloudSyncError? nextUnlockError;
  String generatedCode = 'SYNTH-RECOV-1234-5678';

  void setSummary(SyncDomainSummary summary) {
    enabled[summary.domain] = summary.enabled;
    summaries[summary.domain] = summary;
  }

  @override
  Future<void> openAccount(String accountId) async {}

  @override
  Future<void> deactivate() async {}

  @override
  Future<bool> masterEnabled() async => master;

  @override
  Future<void> setMasterEnabled(bool value) async {
    master = value;
  }

  @override
  Future<bool> domainEnabled(SyncDomain domain) async =>
      enabled[domain] ?? false;

  @override
  Future<void> setDomainEnabled(SyncDomain domain, bool value) async {
    enabled[domain] = value;
    summaries[domain] = summaries[domain]!.copyWith(enabled: value);
  }

  @override
  Future<SyncDomainSummary> domainSummary(SyncDomain domain) async =>
      summaries[domain]!;

  @override
  Future<List<SyncDomainSummary>> allDomainSummaries() async => [
    for (final d in SyncDomain.values) summaries[d]!,
  ];

  @override
  Future<VaultIdentity?> vaultIdentity() async => vault;

  @override
  Future<SyncKvEntry?> getKv(SyncDomain domain, String key) async =>
      kv[(domain, key)];

  @override
  Future<List<SyncKvEntry>> listKv(SyncDomain domain) async => [
    for (final e in kv.entries)
      if (e.key.$1 == domain) e.value,
  ];

  @override
  Future<void> setKv(
    SyncDomain domain,
    String key,
    String? valueJson,
    int nowMs,
  ) async {
    kv[(domain, key)] = SyncKvEntry(
      key: key,
      valueJson: valueJson,
      updatedAt: nowMs,
      locallyModified: true,
    );
  }

  @override
  Future<void> recordSecretChanged(String key, bool present, int nowMs) async {}

  @override
  Future<void> clearPending(SyncDomain domain) async {}

  @override
  Future<void> confirmSecretsApplied(String tokenId) async {}

  @override
  Stream<SyncEvent> subscribeEvents() => _events.stream;

  @override
  Future<CloudSyncPresence> detectPresence() async => presence;

  @override
  Future<List<RemoteVaultHead>> discoverVaults() async => remoteVaults;

  @override
  Future<String> initVault(String passphrase, int nowMs) async {
    initVaultCalls++;
    vault = const VaultIdentity(vaultId: 'vault-1', keyId: 'key-1', version: 1);
    return 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
  }

  @override
  Future<String> unlockVault(String passphrase, {String? vaultId}) async {
    unlockCalls++;
    lastUnlockVaultId = vaultId;
    if (nextUnlockError case final error?) {
      nextUnlockError = null;
      throw error;
    }
    vault = VaultIdentity(
      vaultId: vaultId ?? 'vault-1',
      keyId: 'key-1',
      version: 1,
    );
    return 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
  }

  @override
  Future<int> changePassphrase(String rvkBase64, String newPassphrase) async =>
      2;

  @override
  Future<String> resetVault(String newPassphrase, int nowMs) async {
    resetCalls++;
    vault = const VaultIdentity(
      vaultId: 'vault-new',
      keyId: 'key-2',
      version: 1,
    );
    return 'BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB=';
  }

  @override
  String generateRecoveryPassphrase() => generatedCode;

  Future<SyncDomainSummary> _runSync(
    SyncDomain domain, {
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async {
    if (forceRepublish) {
      forceRepublished.add(domain);
    } else if (push) {
      pushedDomains.add(domain);
    } else {
      pullCalls++;
    }
    final next = summaries[domain]!.copyWith(
      status: SyncStatus.upToDate,
      pendingCount: 0,
      lastSyncedAt: nowMs,
    );
    summaries[domain] = next;
    return next;
  }

  @override
  Future<SyncDomainSummary> syncPreferences({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _runSync(
    SyncDomain.preferences,
    push: push,
    forceRepublish: forceRepublish,
    nowMs: nowMs,
  );

  @override
  Future<SyncDomainSummary> syncPrivatePreferences({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _runSync(
    SyncDomain.privatePreferences,
    push: push,
    forceRepublish: forceRepublish,
    nowMs: nowMs,
  );

  @override
  Future<SyncDomainSummary> syncImportedSchedules({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _runSync(
    SyncDomain.importedSchedules,
    push: push,
    forceRepublish: forceRepublish,
    nowMs: nowMs,
  );

  @override
  Future<SecretsSyncOutcome> syncSecretsVault({
    required String rvkBase64,
    required Map<String, String> localSecrets,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => SecretsSyncOutcome(
    summary: await _runSync(
      SyncDomain.secretsVault,
      push: push,
      forceRepublish: forceRepublish,
      nowMs: nowMs,
    ),
    secretsToStore: const {},
    keysToDelete: const [],
  );

  @override
  Future<SyncDomainSummary> syncAiMemories({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _runSync(
    SyncDomain.aiMemory,
    push: push,
    forceRepublish: forceRepublish,
    nowMs: nowMs,
  );

  @override
  Future<SyncDomainSummary> syncAiHistory({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) => _runSync(
    SyncDomain.aiHistory,
    push: push,
    forceRepublish: forceRepublish,
    nowMs: nowMs,
  );

  @override
  Future<int> fetchAiConversationChunks({
    required String rvkBase64,
    required String conversationId,
  }) async => 0;

  void dispose() => unawaited(_events.close());
}

Future<CloudSyncService> _openService(_FakeCloudSyncBackend backend) async {
  final service = CloudSyncService(
    backend,
    nowMs: () => DateTime.utc(2026, 11, 5, 10, 0).millisecondsSinceEpoch,
  );
  await service.openAccount('acc-1');
  return service;
}

Widget _wrap(Widget child, {CloudSyncService? sync}) => MaterialApp(
  theme: UbaaTheme.light(),
  home: CloudSyncScope(service: sync, child: child),
);

void main() {
  testWidgets('一步开启云端同步支持生成恢复码并默认全开', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final backend = _FakeCloudSyncBackend();
    final service = await _openService(backend);
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      _wrap(CloudSyncPage(service: service), sync: service),
    );
    await tester.pumpAndSettle();

    expect(find.text('未开启云端同步'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-sync-enable-btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('cloud-sync-basic-only')), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('cloud-sync-generate-passphrase')),
    );
    await tester.pumpAndSettle();
    expect(copiedText, backend.generatedCode);

    await tester.tap(find.byKey(const ValueKey('cloud-sync-confirm-enable')));
    await tester.pumpAndSettle();

    expect(backend.initVaultCalls, 1);
    expect(service.value.masterEnabled, isTrue);
    expect(service.value.vaultUnlocked, isTrue);
    for (final d in SyncDomain.values) {
      expect(service.value.domains[d]?.enabled, isTrue);
    }
  });

  testWidgets('免口令基础同步只开启日程与基础偏好，加密项显示需设口令', (tester) async {
    final backend = _FakeCloudSyncBackend();
    final service = await _openService(backend);
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      _wrap(CloudSyncPage(service: service), sync: service),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('cloud-sync-basic-entry')));
    await tester.pumpAndSettle();

    expect(service.value.masterEnabled, isTrue);
    expect(service.value.domains[SyncDomain.agenda]?.enabled, isTrue);
    expect(service.value.domains[SyncDomain.preferences]?.enabled, isTrue);
    expect(service.value.domains[SyncDomain.aiMemory]?.enabled, isFalse);
    expect(find.textContaining('需设口令'), findsWidgets);

    // 展开外观深浅色子开关（默认关）
    await tester.tap(
      find.byKey(const ValueKey('cloud-sync-expand-preferences')),
    );
    await tester.pumpAndSettle();
    final themeSwitch = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('cloud-sync-theme-mode-switch')),
    );
    expect(themeSwitch.value, isFalse);
  });

  testWidgets('口令解锁支持多分支 vaultIds 选择与重置加密同步', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = _FakeCloudSyncBackend()
      ..master = true
      ..vault = const VaultIdentity(vaultId: 'vault-a', keyId: 'k1', version: 1)
      ..nextUnlockError = const CloudSyncError(
        code: 'multi_vault',
        message: '检测到多个加密分支',
        vaultIds: ['vault-aaaa1111', 'vault-bbbb2222'],
      );
    backend.setSummary(
      const SyncDomainSummary(
        domain: SyncDomain.aiMemory,
        enabled: true,
        status: SyncStatus.upToDate,
      ),
    );
    final service = await _openService(backend);
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      _wrap(CloudSyncPage(service: service), sync: service),
    );
    await tester.pumpAndSettle();

    expect(find.text('有加密数据待解锁'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-sync-unlock-btn')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('cloud-sync-unlock-input')),
      'my-passphrase',
    );
    await tester.tap(find.byKey(const ValueKey('cloud-sync-unlock-confirm')));
    await tester.pumpAndSettle();

    expect(find.textContaining('检测到多个加密分支'), findsWidgets);
    await tester.tap(
      find.byKey(const ValueKey('cloud-sync-vault-branch-vault-bbbb2222')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-sync-unlock-confirm')));
    await tester.pumpAndSettle();

    expect(backend.lastUnlockVaultId, 'vault-bbbb2222');
    expect(service.value.vaultUnlocked, isTrue);

    await tester.ensureVisible(
      find.byKey(const ValueKey('cloud-sync-reset-vault-btn')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('cloud-sync-reset-vault-btn')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('cloud-sync-reset-passphrase-input')),
      'brand-new-code',
    );
    await tester.tap(find.byKey(const ValueKey('cloud-sync-reset-confirm')));
    await tester.pumpAndSettle();
    expect(backend.resetCalls, 1);
  });

  testWidgets('outcomeUnknown 展示只读核对与放弃旧核对并重新发布逃生舱', (tester) async {
    final backend = _FakeCloudSyncBackend()..master = true;
    backend.setSummary(
      const SyncDomainSummary(
        domain: SyncDomain.preferences,
        enabled: true,
        status: SyncStatus.outcomeUnknown,
        pendingCount: 1,
      ),
    );
    final service = await _openService(backend);
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      _wrap(CloudSyncPage(service: service), sync: service),
    );
    await tester.pumpAndSettle();

    expect(find.text('上次同步结果待核对'), findsOneWidget);
    expect(find.byKey(const ValueKey('cloud-sync-verify-btn')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cloud-sync-republish-btn')));
    await tester.pumpAndSettle();

    expect(backend.forceRepublished, [SyncDomain.preferences]);
  });

  testWidgets('未完成首次同步（SyncStatus.unverified）展示等待首次同步而非误报强制 WebVPN', (
    tester,
  ) async {
    final backend = _FakeCloudSyncBackend()..master = true;
    backend.setSummary(
      const SyncDomainSummary(
        domain: SyncDomain.preferences,
        enabled: true,
        status: SyncStatus.unverified,
      ),
    );
    final service = await _openService(backend);
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    await tester.pumpWidget(
      _wrap(CloudSyncPage(service: service), sync: service),
    );
    await tester.pumpAndSettle();

    expect(find.text('等待首次同步'), findsOneWidget);
    expect(find.text('尚未同步'), findsOneWidget);
    expect(find.textContaining('强制 WebVPN'), findsNothing);
    expect(find.textContaining('请连接校园网环境'), findsNothing);
  });

  testWidgets('设置页显示云端同步一级入口，首页发现云盘数据时显示恢复横幅', (tester) async {
    final backend = _FakeCloudSyncBackend()
      ..presence = const CloudSyncPresence(
        hasAgenda: true,
        hasPreferences: true,
        hasEncryptedVault: true,
        availableDomains: [SyncDomain.agenda, SyncDomain.preferences],
      );
    final service = await _openService(backend);
    await service.detectCloudSyncPresence();
    addTearDown(() {
      service.dispose();
      backend.dispose();
    });

    // 设置页入口
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: ProfileView(
            user: const UserSummary(username: 'u1'),
            settingsOnly: true,
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            cloudSync: service,
          ),
        ),
        sync: service,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-cloud-sync')), findsOneWidget);

    // 首页恢复横幅
    var opened = 0;
    await tester.pumpWidget(
      _wrap(
        Scaffold(
          body: HomeView(
            state: uiDefaultHomeState(null),
            visible: true,
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onRefresh: () async {},
            onTodoTap: (_) {},
            cloudSync: service,
            onOpenCloudSync: () => opened++,
          ),
        ),
        sync: service,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('home-cloud-sync-restore-banner')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('home-cloud-sync-restore')));
    await tester.pumpAndSettle();
    expect(opened, 1);

    await tester.tap(find.byKey(const ValueKey('home-cloud-sync-dismiss')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('home-cloud-sync-restore-banner')),
      findsNothing,
    );
  });
}
