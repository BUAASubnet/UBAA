import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:ubaa_bindings/ubaa_bindings.dart' show ValueDomain;

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final _testRvk = base64Encode(List<int>.generate(32, (i) => i + 1));
const _testProfileUuid = '00112233445566778899aabbccddeeff';

void main() {
  late _MemoryMaterialTransport transport;
  late LocalAccountStore accounts;
  late String accountId;
  setUp(() async {
    transport = _MemoryMaterialTransport();
    accounts = LocalAccountStore(SecureStorage(transport: transport));
    final account = await accounts.activate('20260001', 'pw');
    accountId = account.id;
    await accounts.attach(account, initialPrefs: {});
  });
  test('远端轮换邮箱密码、解绑与别名同步即时更新 Core 内存，且旧代次失败不误删新密码或推墓碑', () async {
    final backend = _FakeCloudSyncBackend();
    final fakeMail = _SyncTestMailService();
    final client = FakeBridgeSessionClient()
      ..fakeCloudSyncBackend = backend
      ..fakeMailService = fakeMail;
    await accounts.secrets.saveMail(
      const MailCredential(
        email: '20260001@buaa.edu.cn',
        password: 'pass_v1',
        aliases: ['old@buaa.edu.cn'],
      ),
      notify: false,
    );
    final temp = await Directory.systemTemp.createTemp('mail-sync-');
    addTearDown(() => temp.delete(recursive: true));
    final session = AppSession(
      temporaryDirectory: temp,
      configDir: 'fixture',
      localAccountStore: accounts,
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await Future<void>.delayed(Duration.zero);

    expect(fakeMail.setCalls, hasLength(1));
    expect(fakeMail.setCalls.last.password, 'pass_v1');
    final attachments = await createMailTemporaryDirectory(root: temp);
    final oldEpoch = (await fakeMail.bindingStatus()).bindingEpoch;

    final sync = session.current.cloudSync!;
    await sync.enableCloudSync(passphrase: 'strong-passphrase');
    backend.changed.clear();

    // 1. 远端拉取轮换后的 pass_v2：立即同步到 Core 内存并更新 bindingEpoch
    backend.kv[SyncDomain.privatePreferences]!['mail_aliases'] = jsonEncode([
      'alias1@buaa.edu.cn',
    ]);
    backend.nextSecretsOutcome = SecretsSyncOutcome(
      summary: SyncDomainSummary(
        domain: SyncDomain.secretsVault,
        enabled: true,
        status: SyncStatus.upToDate,
        lastSyncedAt: 200,
      ),
      secretsToStore: {
        'mail_password': jsonEncode({
          'email': '20260001@buaa.edu.cn',
          'password': 'pass_v2',
        }),
      },
      keysToDelete: const [],
      applyTokenId: 'tok-rot',
    );
    await sync.pullAll(background: false);
    expect((await accounts.secrets.readMail())?.password, 'pass_v2');
    expect(fakeMail.setCalls.last.password, 'pass_v2');
    expect(fakeMail.setCalls.last.aliases, ['alias1@buaa.edu.cn']);
    final rotatedEpoch = (await fakeMail.bindingStatus()).bindingEpoch;
    expect(rotatedEpoch, greaterThan(oldEpoch));

    // 2. 旧代次（pass_v1）认证失败触发 clearStoredMailIfStale：绝不删 pass_v2，也不推墓碑
    await session.current.clearStoredMailIfStale(failedBindingEpoch: oldEpoch);
    expect((await accounts.secrets.readMail())?.password, 'pass_v2');
    expect(backend.changed, isEmpty);
    expect(await attachments.exists(), isTrue);
    expect((await fakeMail.bindingStatus()).bound, isTrue);

    // 3. 远端仅更新 mail_aliases（私密偏好）：即时刷新 Core 内存别名
    backend.nextSecretsOutcome = null;
    backend.kv[SyncDomain.privatePreferences]!['mail_aliases'] = jsonEncode([
      'alias2@buaa.edu.cn',
    ]);
    await sync.pullAll(background: false);
    expect(fakeMail.setCalls.last.password, 'pass_v2');
    expect(fakeMail.setCalls.last.aliases, ['alias2@buaa.edu.cn']);

    // 4. 远端解绑（toDelete 含 mail_password）：清空安全存储并立即清空 Core 内存
    backend.nextSecretsOutcome = SecretsSyncOutcome(
      summary: SyncDomainSummary(
        domain: SyncDomain.secretsVault,
        enabled: true,
        status: SyncStatus.upToDate,
        lastSyncedAt: 300,
      ),
      secretsToStore: const {},
      keysToDelete: const ['mail_password'],
      applyTokenId: 'tok-del',
    );
    await sync.pullAll(background: false);
    expect(await accounts.secrets.readMail(), isNull);
    expect(fakeMail.clearCalls, 1);
    expect(await attachments.exists(), isFalse);
    expect((await fakeMail.bindingStatus()).bound, isFalse);
  });

  test('邮箱绑定、失效和模型密钥增删会通知同步服务', () async {
    final backend = _FakeCloudSyncBackend();
    final client = FakeBridgeSessionClient()..fakeCloudSyncBackend = backend;
    final session = AppSession(
      configDir: 'fixture',
      localAccountStore: accounts,
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await Future<void>.delayed(Duration.zero);
    expect(session.current.cloudSync!.isOpened, isTrue);
    await accounts.secrets.saveMail(
      const MailCredential(
        email: 'test@example.invalid',
        password: 'mail-test',
      ),
    );
    await accounts.secrets.clearMail();
    await accounts.profiles.save(
      const AiProfile(
        id: '',
        name: '合成',
        baseUrl: 'https://example.invalid',
        model: 'model',
        apiKey: 'synthetic-key',
        consentConfirmed: true,
      ),
    );
    final id = (await accounts.profiles.load()).single.id;
    await accounts.profiles.delete(id);
    expect(backend.changed, [
      ('mail_password', true),
      ('mail_password', false),
      ('ai_api_key.$id', true),
      ('ai_api_key.$id', false),
    ]);
  });

  test('一步开启全量同步缓存 RVK 并启用全部域，免口令模式仅开基础域', () async {
    final backend = _FakeCloudSyncBackend();
    final vaultKeys = accounts.secrets;
    final service = CloudSyncService(
      backend,
      secrets: () => vaultKeys,
      nowMs: () => 100000,
    );
    addTearDown(service.dispose);

    await service.openAccount(accountId);
    await service.enableBasicCloudSyncOnly();
    expect(service.value.masterEnabled, isTrue);
    expect(service.value.vaultUnlocked, isFalse);
    expect(backend.enabledDomains[SyncDomain.agenda], isTrue);
    expect(backend.enabledDomains[SyncDomain.preferences], isTrue);
    expect(backend.enabledDomains[SyncDomain.aiMemory], isFalse);
    expect(backend.enabledDomains[SyncDomain.secretsVault], isFalse);

    await service.enableCloudSync(passphrase: 'strong-passphrase');
    expect(service.value.vaultUnlocked, isTrue);
    expect(await vaultKeys.readRvk(), _testRvk);
    for (final domain in SyncDomain.values) {
      expect(backend.enabledDomains[domain], isTrue);
    }
    expect(backend.initVaultCalls, 1);

    await service.lockLocalVault();
    expect(service.value.vaultUnlocked, isFalse);
    expect(await vaultKeys.readRvk(), isNull);
  });

  test('停用同步与登出均取消挂起防抖，退出仍保留本机 RVK', () async {
    final backend = _FakeCloudSyncBackend();
    final vaultKeys = accounts.secrets;
    final service = CloudSyncService(
      backend,
      secrets: () => vaultKeys,
      debounceDuration: const Duration(milliseconds: 50),
      aiHistoryDebounceDuration: const Duration(milliseconds: 50),
      nowMs: () => 100000,
    );
    addTearDown(service.dispose);

    await service.openAccount(accountId);
    await service.enableCloudSync(passphrase: 'strong-passphrase');
    backend.syncCalls.clear();

    await service.setPreference('accent', 'teal');
    service.scheduleAiHistoryPush();
    await service.disableCloudSync();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(service.value.masterEnabled, isFalse);
    expect(backend.syncCalls, isEmpty);

    await service.enableCloudSync(passphrase: 'strong-passphrase');
    expect(await vaultKeys.readRvk(), _testRvk);
    await service.handleLogout();
    expect(await vaultKeys.readRvk(), _testRvk);
    expect(service.value.vaultUnlocked, isFalse);
    expect(service.value.opened, isFalse);
  });

  test('AI 同步模板剥离敏感字段，远端新 AI 配置强制重置授权与探测', () async {
    final backend = _FakeCloudSyncBackend();
    final aiStore = accounts.profiles;
    final mailStore = accounts.secrets;
    await aiStore.save(
      const AiProfile(
        id: '',
        name: 'My Model',
        baseUrl: 'https://api.example.com/v1',
        model: 'gpt-test',
        apiKey: 'sk-local-secret',
        consentConfirmed: true,
        probe: (
          streaming: AiSupport.supported,
          tools: AiSupport.supported,
          vision: AiSupport.unknown,
          reasoning: AiSupport.unknown,
          nonStreaming: false,
        ),
      ),
    );
    await mailStore.saveMail(
      const MailCredential(
        email: 'alice@buaa.edu.cn',
        password: 'mail-app-password',
        aliases: ['alias1@buaa.edu.cn'],
      ),
    );

    final vaultKeys = accounts.secrets;
    final service = CloudSyncService(
      backend,
      secrets: () => vaultKeys,
      aiProfiles: () => aiStore,

      nowMs: () => 200000,
    );
    addTearDown(service.dispose);

    await service.openAccount(accountId);
    backend.kv[SyncDomain.preferences]!.addAll(
      await accounts.listValues(ValueDomain.preferences),
    );
    backend.kv[SyncDomain.privatePreferences]!.addAll(
      await accounts.listValues(ValueDomain.privatePreferences),
    );
    final templateKey = backend.kv[SyncDomain.preferences]!.keys.singleWhere(
      (k) => k.startsWith('ai_template.'),
    );
    final templateJson = backend.kv[SyncDomain.preferences]![templateKey]!;
    expect(templateJson, isNot(contains('sk-local-secret')));
    expect(templateJson, isNot(contains('apiKey')));
    expect(templateJson, isNot(contains('consentConfirmed')));
    expect(templateJson, isNot(contains('probe')));
    expect(
      backend.kv[SyncDomain.privatePreferences]?['mail_aliases'],
      '["alias1@buaa.edu.cn"]',
    );

    // 模拟远端导入一个新的 AI 模型模板与 E2EE API Key，必须强制 consentConfirmed=false、probe=null
    backend.kv[SyncDomain.preferences]!['ai_template.$_testProfileUuid'] =
        jsonEncode({
          'id': _testProfileUuid,
          'name': 'Remote Model',
          'baseUrl': 'https://remote.example.com/v1',
          'model': 'remote-model',
          'protocol': 'openAiChat',
          'dialect': 'auto',
          // 即使远端 JSON 携带这些字段也必须被忽略并重置
          'consentConfirmed': true,
          'probe': {'streaming': 'supported', 'tools': 'supported'},
        });
    backend.nextSecretsOutcome = SecretsSyncOutcome(
      summary: const SyncDomainSummary(
        domain: SyncDomain.secretsVault,
        enabled: true,
        status: SyncStatus.upToDate,
        lastSyncedAt: 200500,
      ),
      secretsToStore: {
        'ai_api_key.$_testProfileUuid': 'sk-remote-secret',
        'mail_password': jsonEncode({
          'email': 'alice@buaa.edu.cn',
          'password': 'remote-mail-password',
        }),
      },
      keysToDelete: const [],
      applyTokenId: 'tok-123',
    );
    await vaultKeys.writeRvk(_testRvk);
    await backend.setMasterEnabled(true);
    await service.openAccount(accountId);
    await service.pullAll(background: false);

    final loaded = await aiStore.load();
    final remote = loaded.firstWhere((p) => p.id == _testProfileUuid);
    expect(remote.apiKey, 'sk-remote-secret');
    expect(remote.consentConfirmed, isFalse);
    expect(remote.probe, isNull);
    expect((await mailStore.readMail())?.password, 'remote-mail-password');
    expect(backend.confirmedTokens, ['tok-123']);
  });

  test('安全存储写入失败时不确认 confirmSecretsApplied', () async {
    final backend = _FakeCloudSyncBackend();
    final mailStore = accounts.secrets;
    final vaultKeys = accounts.secrets;
    await vaultKeys.writeRvk(_testRvk);
    final service = CloudSyncService(
      backend,
      secrets: () => vaultKeys,

      nowMs: () => 300000,
    );
    addTearDown(service.dispose);

    backend.nextSecretsOutcome = SecretsSyncOutcome(
      summary: const SyncDomainSummary(
        domain: SyncDomain.secretsVault,
        enabled: true,
        status: SyncStatus.upToDate,
        lastSyncedAt: 300000,
      ),
      secretsToStore: {
        'mail_password': jsonEncode({
          'email': 'alice@buaa.edu.cn',
          'password': 'new-password',
        }),
      },
      keysToDelete: const [],
      applyTokenId: 'tok-should-not-confirm',
    );
    await backend.setMasterEnabled(true);
    await service.openAccount(accountId);
    await service.pullAll(background: true);
    expect(backend.confirmedTokens, ['tok-should-not-confirm']);
    expect((await mailStore.readMail())?.password, 'new-password');
    backend.confirmedTokens.clear();

    transport.failWrite = true;
    await service.pullAll(background: false);
    expect(backend.confirmedTokens, isEmpty);
  });

  test('前台恢复 3 分钟冷却、局部失败隔离、outcomeUnknown 不自动重试', () async {
    var now = 1000000;
    final backend = _FakeCloudSyncBackend();
    final service = CloudSyncService(
      backend,
      nowMs: () => now,
      resumeCooldown: const Duration(minutes: 3),
    );
    addTearDown(service.dispose);

    await service.openAccount(accountId);
    await service.enableCloudSync(passphrase: 'pass');
    backend.syncCalls.clear();

    // 冷却期内（< 3 分钟）切回前台不拉取
    now += const Duration(minutes: 2).inMilliseconds;
    await service.onAppResumed();
    expect(backend.syncCalls, isEmpty);

    // 超过 3 分钟且某域失败时，其他域仍正常拉取
    now += const Duration(minutes: 2).inMilliseconds;
    backend.failDomain = SyncDomain.preferences;
    await service.onAppResumed();
    expect(backend.syncCalls, contains((SyncDomain.preferences, false)));
    expect(backend.syncCalls, contains((SyncDomain.privatePreferences, false)));

    // outcomeUnknown 域在网络恢复时绝不自动重试 push
    backend.failDomain = null;
    backend.setStatus(
      SyncDomain.preferences,
      SyncStatus.outcomeUnknown,
      pendingCount: 2,
    );
    await service.openAccount(accountId);
    backend.syncCalls.clear();
    await service.onNetworkRestored();
    expect(
      backend.syncCalls.where((c) => c == (SyncDomain.preferences, true)),
      isEmpty,
    );
  });

  test('P1-2 回归：推送合并私密偏好仍刷新邮箱别名，且凭据确认后再触发邮件回调与通知重同步', () async {
    final backend = _FakeCloudSyncBackend();
    final mailStore = accounts.secrets;
    await mailStore.writeRvk(_testRvk);
    await mailStore.saveMail(
      const MailCredential(
        email: 'alice@buaa.edu.cn',
        password: 'initial-password',
      ),
      notify: false,
    );

    final events = <String>[];
    accounts.onMailSecretChanged = () => events.add('onMailSecretChanged');
    final service = CloudSyncService(
      backend,
      secrets: () => mailStore,
      onRemoteMailChanged: (cred) async {
        events.add(
          'onRemoteMailChanged:${cred?.password ?? "null"}:${cred?.aliases.join(",") ?? ""}',
        );
      },
      nowMs: () => 500000,
    );
    addTearDown(service.dispose);

    backend.onConfirmToken = (tokenId) => events.add('confirm:$tokenId');
    await backend.setMasterEnabled(true);
    await service.openAccount(accountId);

    // 1. 推送（push=true）私密偏好期间 Core 合入了远端 mail_aliases -> 必须触发 onRemoteMailChanged 刷新别名。
    backend.kv[SyncDomain.privatePreferences]!['mail_aliases'] = jsonEncode([
      'pushed-merge@buaa.edu.cn',
    ]);
    events.clear();
    await service.pushDomain(SyncDomain.privatePreferences);
    expect(
      events,
      contains('onRemoteMailChanged:initial-password:pushed-merge@buaa.edu.cn'),
    );

    // 2. secretsVault 同步拉取新密码 -> 必须先 confirmSecretsApplied 提交最终代次，
    //    再调用 onRemoteMailChanged 和 onMailSecretChanged！
    backend.nextSecretsOutcome = SecretsSyncOutcome(
      summary: const SyncDomainSummary(
        domain: SyncDomain.secretsVault,
        enabled: true,
        status: SyncStatus.upToDate,
        lastSyncedAt: 500000,
      ),
      secretsToStore: {
        'mail_password': jsonEncode({
          'email': 'alice@buaa.edu.cn',
          'password': 'rotated-password',
        }),
      },
      keysToDelete: const [],
      applyTokenId: 'tok-order-check',
    );
    events.clear();
    await service.pullAll(background: false);
    final confirmIdx = events.indexOf('confirm:tok-order-check');
    final remoteIdx = events.indexWhere(
      (e) => e.startsWith('onRemoteMailChanged:rotated-password:'),
    );
    final secretChangedIdx = events.indexOf('onMailSecretChanged');
    expect(confirmIdx, greaterThanOrEqualTo(0));
    expect(remoteIdx, greaterThan(confirmIdx));
    expect(secretChangedIdx, greaterThan(confirmIdx));
  });
}

final class _MemoryMaterialTransport extends MemorySecureStorageTransport {
  bool failWrite = false;

  @override
  Future<void> write(String key, String value) async {
    if (failWrite) throw StateError('合成写入失败');
    await super.write(key, value);
  }
}

final class _FakeCloudSyncBackend implements CloudSyncBackend {
  bool _master = false;
  final Map<SyncDomain, bool> enabledDomains = {
    for (final d in SyncDomain.values) d: true,
  };
  final Map<SyncDomain, SyncDomainSummary> _summaries = {
    for (final d in SyncDomain.values)
      d: SyncDomainSummary(
        domain: d,
        enabled: true,
        status: SyncStatus.upToDate,
      ),
  };
  final Map<SyncDomain, Map<String, String?>> kv = {
    for (final d in SyncDomain.values) d: <String, String?>{},
  };
  final List<(SyncDomain, bool)> syncCalls = [];
  final List<String> confirmedTokens = [];
  void Function(String tokenId)? onConfirmToken;
  final StreamController<SyncEvent> _events =
      StreamController<SyncEvent>.broadcast();
  int initVaultCalls = 0;

  SyncDomain? failDomain;
  SecretsSyncOutcome? nextSecretsOutcome;

  void setStatus(
    SyncDomain domain,
    SyncStatus status, {
    int pendingCount = 0,
    int? lastSyncedAt,
  }) {
    _summaries[domain] = SyncDomainSummary(
      domain: domain,
      enabled: enabledDomains[domain] ?? true,
      status: status,
      pendingCount: pendingCount,
      lastSyncedAt: lastSyncedAt,
    );
  }

  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<bool> masterEnabled() async => _master;
  @override
  Future<void> setMasterEnabled(bool enabled) async => _master = enabled;
  @override
  Future<bool> domainEnabled(SyncDomain domain) async =>
      enabledDomains[domain] ?? false;
  @override
  Future<void> setDomainEnabled(SyncDomain domain, bool enabled) async {
    enabledDomains[domain] = enabled;
    _summaries[domain] = _summaries[domain]!.copyWith(enabled: enabled);
  }

  @override
  Future<SyncDomainSummary> domainSummary(SyncDomain domain) async =>
      _summaries[domain]!;
  @override
  Future<List<SyncDomainSummary>> allDomainSummaries() async =>
      _summaries.values.toList(growable: false);
  @override
  Future<VaultIdentity?> vaultIdentity() async => initVaultCalls == 0
      ? null
      : const VaultIdentity(vaultId: 'v1', keyId: 'k1', version: 1);

  @override
  Future<SyncKvEntry?> getKv(SyncDomain domain, String key) async {
    final map = kv[domain]!;
    if (!map.containsKey(key)) return null;
    return SyncKvEntry(
      key: key,
      valueJson: map[key],
      updatedAt: 1,
      locallyModified: false,
    );
  }

  @override
  Future<List<SyncKvEntry>> listKv(SyncDomain domain) async => [
    for (final e in kv[domain]!.entries)
      SyncKvEntry(
        key: e.key,
        valueJson: e.value,
        updatedAt: 1,
        locallyModified: false,
      ),
  ];

  @override
  Future<void> setKv(
    SyncDomain domain,
    String key,
    String? valueJson,
    int nowMs,
  ) async {
    kv[domain]![key] = valueJson;
  }

  @override
  Future<void> disableSync() async {
    _master = false;
  }

  @override
  Future<void> resetSyncMetadata() async {
    _master = false;
  }

  final changed = <(String, bool)>[];
  @override
  Future<void> recordSecretChanged(String key, bool present, int nowMs) async {
    changed.add((key, present));
  }

  @override
  Future<void> clearPending(SyncDomain domain) async {}
  @override
  Future<void> confirmSecretsApplied(String tokenId) async {
    confirmedTokens.add(tokenId);
    onConfirmToken?.call(tokenId);
  }

  @override
  Stream<SyncEvent> subscribeEvents() => _events.stream;
  @override
  Future<CloudSyncPresence> detectPresence() async => const CloudSyncPresence(
    hasAgenda: true,
    hasPreferences: true,
    hasEncryptedVault: true,
    availableDomains: SyncDomain.values,
  );
  @override
  Future<List<RemoteVaultHead>> discoverVaults() async => const [];
  @override
  Future<String> initVault(String passphrase, int nowMs) async {
    initVaultCalls++;
    return _testRvk;
  }

  @override
  Future<String> unlockVault(String passphrase, {String? vaultId}) async =>
      _testRvk;
  @override
  Future<int> changePassphrase(String rvkBase64, String newPassphrase) async =>
      2;
  @override
  Future<String> resetVault(String newPassphrase, int nowMs) async => _testRvk;
  @override
  String generateRecoveryPassphrase() => 'AAAA-BBBB-CCCC-DDDD';

  SyncDomainSummary _recordSync(SyncDomain domain, bool push, int nowMs) {
    syncCalls.add((domain, push));
    if (failDomain == domain) {
      throw const CloudSyncError(code: 'network_error', message: 'offline');
    }
    final summary = SyncDomainSummary(
      domain: domain,
      enabled: enabledDomains[domain] ?? true,
      status: _summaries[domain]!.status == SyncStatus.outcomeUnknown && !push
          ? SyncStatus.outcomeUnknown
          : SyncStatus.upToDate,
      lastSyncedAt: nowMs,
    );
    _summaries[domain] = summary;
    _events.add(SyncEvent.summary(summary));
    return summary;
  }

  @override
  Future<SyncDomainSummary> syncPreferences({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => _recordSync(SyncDomain.preferences, push, nowMs);

  @override
  Future<SyncDomainSummary> syncPrivatePreferences({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => _recordSync(SyncDomain.privatePreferences, push, nowMs);

  @override
  Future<SyncDomainSummary> syncImportedSchedules({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => _recordSync(SyncDomain.importedSchedules, push, nowMs);

  @override
  Future<SecretsSyncOutcome> syncSecretsVault({
    required String rvkBase64,
    required Map<String, String> localSecrets,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async {
    final summary = _recordSync(SyncDomain.secretsVault, push, nowMs);
    return nextSecretsOutcome ??
        SecretsSyncOutcome(
          summary: summary,
          secretsToStore: const {},
          keysToDelete: const [],
        );
  }

  @override
  Future<SyncDomainSummary> syncAiMemories({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => _recordSync(SyncDomain.aiMemory, push, nowMs);

  @override
  Future<SyncDomainSummary> syncAiHistory({
    required String rvkBase64,
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async => _recordSync(SyncDomain.aiHistory, push, nowMs);

  @override
  Future<int> fetchAiConversationChunks({
    required String rvkBase64,
    required String conversationId,
  }) async => 2;
}

final class _SyncTestMailService implements MailService {
  MailBindingStatus _status = const MailBindingStatus(
    aliases: [],
    bound: false,
    bindingEpoch: 0,
  );
  final setCalls = <({String email, String password, List<String> aliases})>[];
  int clearCalls = 0;

  @override
  Future<MailBindingStatus> bindingStatus() async => _status;

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) async {
    setCalls.add((
      email: email,
      password: password,
      aliases: List<String>.of(aliases),
    ));
    _status = MailBindingStatus(
      aliases: List<String>.of(aliases),
      bound: true,
      email: email,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  Future<MailBindingStatus> clearCredential() async {
    clearCalls++;
    _status = MailBindingStatus(
      aliases: const [],
      bound: false,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
