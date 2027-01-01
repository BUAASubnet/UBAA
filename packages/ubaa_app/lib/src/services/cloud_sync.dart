import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

/// 统一多域云端同步协调服务（管理生命周期、RVK 安全缓存、防抖、自动化触发与高敏凭据闭环）。
final class CloudSyncService extends ChangeNotifier
    implements ValueListenable<CloudSyncSnapshot> {
  CloudSyncService(
    this._backend, {
    SyncVaultKeyStore? Function()? vaultKeyStore,
    AgendaService? Function()? agenda,
    AiProfileStore? Function()? aiProfiles,
    MailCredentialStore? Function()? mailCredentials,
    Future<bool> Function()? recoverAuth,
    void Function(Map<String, String?> applied)? onRemotePreferencesApplied,
    void Function(Map<String, String?> applied)?
    onRemotePrivatePreferencesApplied,
    int Function()? nowMs,
    Duration debounceDuration = const Duration(seconds: 5),
    Duration aiHistoryDebounceDuration = const Duration(seconds: 30),
    Duration resumeCooldown = const Duration(minutes: 3),
  }) : _vaultKeyStore = vaultKeyStore,
       _agenda = agenda,
       _aiProfiles = aiProfiles,
       _mailCredentials = mailCredentials,
       _recoverAuth = recoverAuth,
       _onRemotePreferencesApplied = onRemotePreferencesApplied,
       _onRemotePrivatePreferencesApplied = onRemotePrivatePreferencesApplied,
       _nowMs = nowMs ?? (() => clock.now().millisecondsSinceEpoch),
       _debounceDuration = debounceDuration,
       _aiHistoryDebounceDuration = aiHistoryDebounceDuration,
       _resumeCooldown = resumeCooldown;

  static const _aiTemplatePrefix = 'ai_template.';
  static const _aiApiKeyPrefix = 'ai_api_key.';
  static const _mailPasswordKey = 'mail_password';
  static const _mailAliasesKey = 'mail_aliases';
  static const _syncThemeModeKey = 'sync_theme_mode';

  final CloudSyncBackend _backend;
  final SyncVaultKeyStore? Function()? _vaultKeyStore;
  final AgendaService? Function()? _agenda;
  final AiProfileStore? Function()? _aiProfiles;
  final MailCredentialStore? Function()? _mailCredentials;
  final Future<bool> Function()? _recoverAuth;
  void Function(Map<String, String?> applied)? _onRemotePreferencesApplied;
  void Function(Map<String, String?> applied)?
  _onRemotePrivatePreferencesApplied;
  final int Function() _nowMs;
  final Duration _debounceDuration;
  final Duration _aiHistoryDebounceDuration;
  final Duration _resumeCooldown;

  CloudSyncSnapshot _snapshot = const CloudSyncSnapshot();
  @override
  CloudSyncSnapshot get value => _snapshot;

  StreamSubscription<SyncEvent>? _eventSub;
  String? _accountId;
  String? _rvkBase64;
  int _generation = 0;
  bool _disposed = false;
  bool _presenceProbed = false;
  final Set<SyncDomain> _dirtyDomains = {};
  final Map<SyncDomain, Timer> _debounceTimers = {};
  Timer? _aiHistoryTimer;
  Future<void> _serialTail = Future<void>.value();

  void setRemotePreferenceCallbacks({
    void Function(Map<String, String?> applied)? onPreferences,
    void Function(Map<String, String?> applied)? onPrivatePreferences,
  }) {
    _onRemotePreferencesApplied = onPreferences;
    _onRemotePrivatePreferencesApplied = onPrivatePreferences;
  }

  void _emit(CloudSyncSnapshot next) {
    if (_disposed) return;
    _snapshot = next;
    notifyListeners();
  }

  bool get isOpened => _snapshot.opened && _accountId != null && !_disposed;

  /// 打开当前账号同步库、恢复 OS 安全存储中的 RVK 缓存并订阅事件流。
  Future<void> openAccount(String accountId) async {
    if (_disposed) return;
    final generation = ++_generation;
    _cancelAllTimers();
    await _eventSub?.cancel();
    _eventSub = null;
    _rvkBase64 = null;
    _presenceProbed = false;

    await _backend.openAccount(accountId);
    if (_disposed || generation != _generation) return;
    _accountId = accountId;

    String? cachedRvk;
    try {
      cachedRvk = await _vaultKeyStore?.call()?.read();
    } on Object {
      cachedRvk = null;
    }
    if (_disposed || generation != _generation) return;
    _rvkBase64 = cachedRvk;

    _eventSub = _backend.subscribeEvents().listen((event) {
      if (_disposed || generation != _generation) return;
      _handleEvent(event);
    }, onError: (Object _) {});

    await _refreshSnapshot(generation, opened: true);
  }

  void _handleEvent(SyncEvent event) {
    switch (event.kind) {
      case SyncEventKind.phase:
        final nextPhase = event.phase ?? SyncPhase.idle;
        _emit(
          _snapshot.copyWith(
            activePhase: nextPhase,
            busy: nextPhase != SyncPhase.idle,
          ),
        );
      case SyncEventKind.summary:
        final summary = event.summary;
        if (summary == null) return;
        final nextDomains = Map<SyncDomain, SyncDomainSummary>.of(
          _snapshot.domains,
        )..[summary.domain] = summary;
        final lastSuccess = _latestSyncTime(nextDomains.values);
        _emit(
          _snapshot.copyWith(
            domains: Map.unmodifiable(nextDomains),
            lastSuccessfulSyncAt: lastSuccess,
          ),
        );
    }
  }

  Future<void> _refreshSnapshot(int generation, {bool? opened}) async {
    final master = await _backend.masterEnabled();
    final summaries = await _backend.allDomainSummaries();
    final vault = await _backend.vaultIdentity();
    final syncThemeEntry = await _backend.getKv(
      SyncDomain.preferences,
      _syncThemeModeKey,
    );
    if (_disposed || generation != _generation) return;
    final domainMap = <SyncDomain, SyncDomainSummary>{
      for (final s in summaries) s.domain: s,
    };
    _emit(
      _snapshot.copyWith(
        opened: opened ?? _snapshot.opened,
        masterEnabled: master,
        vaultUnlocked: _rvkBase64 != null,
        vaultIdentity: vault,
        clearVaultIdentity: vault == null,
        domains: Map.unmodifiable(domainMap),
        syncThemeMode: syncThemeEntry?.valueJson == 'true',
        lastSuccessfulSyncAt: _latestSyncTime(domainMap.values),
      ),
    );
  }

  int? _latestSyncTime(Iterable<SyncDomainSummary> summaries) {
    int? maxTs;
    for (final s in summaries) {
      final ts = s.lastSyncedAt;
      if (ts != null && (maxTs == null || ts > maxTs)) {
        maxTs = ts;
      }
    }
    return maxTs ?? _snapshot.lastSuccessfulSyncAt;
  }

  AgendaTime _agendaNow() {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      _nowMs(),
      isUtc: true,
    ).add(const Duration(hours: 8));
    String p2(int v) => v.toString().padLeft(2, '0');
    return AgendaTime(
      rfc3339:
          '${dt.year.toString().padLeft(4, '0')}-${p2(dt.month)}-${p2(dt.day)}T${p2(dt.hour)}:${p2(dt.minute)}:${p2(dt.second)}+08:00',
      timezone: 'Asia/Shanghai',
    );
  }

  /// 幂等的一次性旧偏好迁移：由 Core `sync_legacy_imports` 保证只导入一次。
  Future<void> importLegacyPreferencesOnce(Map<String, String> entries) async {
    if (!isOpened || entries.isEmpty) return;
    final generation = _generation;
    await _backend.importLegacyPreferences(entries, _nowMs());
    if (_disposed || generation != _generation) return;
    await _refreshSnapshot(generation);
  }

  /// 收集现有本地 AI 非密钥模板与邮箱别名并连同外部旧偏好一起一次性导入。
  Future<void> importLegacyAccountData({
    Map<String, String> legacyPreferences = const {},
  }) async {
    if (!isOpened) return;
    final entries = Map<String, String>.of(legacyPreferences);
    try {
      final profiles = await _aiProfiles?.call()?.load();
      if (profiles != null) {
        for (final profile in profiles) {
          entries['$_aiTemplatePrefix${profile.id}'] = jsonEncode(
            profile.toSyncTemplate(),
          );
        }
      }
    } on Object {
      // 安全存储暂不可读时不阻断普通偏好导入。
    }
    if (entries.isNotEmpty) {
      await importLegacyPreferencesOnce(entries);
    }
    try {
      final aliases = await _mailCredentials?.call()?.readAliases();
      if (aliases != null && aliases.isNotEmpty) {
        final existing = await _backend.getKv(
          SyncDomain.privatePreferences,
          _mailAliasesKey,
        );
        if (existing == null) {
          await _backend.setKv(
            SyncDomain.privatePreferences,
            _mailAliasesKey,
            jsonEncode(aliases),
            _nowMs(),
          );
        }
      }
    } on Object {
      // 邮箱别名读取失败不阻断其他偏好迁移。
    }
  }

  /// 一步开启全量默认同步：
  /// 1. 开启总开关与全部同步域默认开启
  /// 2. 初始化或解锁云端保险库并缓存 RVK 到 OS 安全存储
  /// 3. 启用日程同步
  /// 4. 立即执行全量同步
  Future<void> enableCloudSync({required String passphrase}) async {
    if (!isOpened) {
      throw const CloudSyncError(code: 'inactive', message: '同步服务尚未就绪');
    }
    final generation = _generation;
    _emit(_snapshot.copyWith(busy: true, clearLastError: true));
    try {
      final vaults = await _backend.discoverVaults();
      final String rvk;
      if (vaults.isEmpty) {
        rvk = await _backend.initVault(passphrase, _nowMs());
      } else {
        rvk = await _backend.unlockVault(
          passphrase,
          vaultId: vaults.length == 1 ? vaults.first.vaultId : null,
        );
      }
      if (_disposed || generation != _generation) return;
      await _cacheRvk(rvk);
      await _backend.setMasterEnabled(true);
      for (final domain in SyncDomain.values) {
        await _backend.setDomainEnabled(domain, true);
      }
      await _refreshSnapshot(generation);
      await _enableAgendaIfNeeded();
      await syncAll(forcePush: true);
    } on Object catch (error) {
      if (!_disposed && generation == _generation) {
        _emit(_snapshot.copyWith(busy: false, lastError: error));
      }
      rethrow;
    } finally {
      if (!_disposed && generation == _generation && _snapshot.busy) {
        _emit(_snapshot.copyWith(busy: false, activePhase: SyncPhase.idle));
      }
    }
  }

  /// 免口令模式：仅启用日程与基础偏好同步，E2EE 域保持暂停。
  Future<void> enableBasicCloudSyncOnly() async {
    if (!isOpened) {
      throw const CloudSyncError(code: 'inactive', message: '同步服务尚未就绪');
    }
    final generation = _generation;
    _emit(_snapshot.copyWith(busy: true, clearLastError: true));
    try {
      await _backend.setMasterEnabled(true);
      await _backend.setDomainEnabled(SyncDomain.agenda, true);
      await _backend.setDomainEnabled(SyncDomain.preferences, true);
      for (final domain in SyncDomain.values) {
        if (domain.requiresVault) {
          await _backend.setDomainEnabled(domain, false);
        }
      }
      await _refreshSnapshot(generation);
      await _enableAgendaIfNeeded();
      await pullAll(background: false);
    } on Object catch (error) {
      if (!_disposed && generation == _generation) {
        _emit(_snapshot.copyWith(busy: false, lastError: error));
      }
      rethrow;
    } finally {
      if (!_disposed && generation == _generation && _snapshot.busy) {
        _emit(_snapshot.copyWith(busy: false, activePhase: SyncPhase.idle));
      }
    }
  }

  Future<void> _enableAgendaIfNeeded() async {
    final agenda = _agenda?.call();
    if (agenda == null || !agenda.supportsSync || agenda.syncEnabled) return;
    try {
      await agenda.sync(AgendaSyncAction.createConfirmed, _agendaNow());
    } on Object {
      // 局部失败不阻断其他域启用。
    }
  }

  /// 停用云端同步：关闭总开关、停用日程同步、取消所有防抖与排队任务，保留本机与云端数据。
  Future<void> disableCloudSync() async {
    if (!isOpened) return;
    final generation = _generation;
    _cancelAllTimers();
    await _backend.setMasterEnabled(false);
    final agenda = _agenda?.call();
    if (agenda != null && agenda.supportsSync) {
      try {
        await agenda.disableSync();
      } on Object {
        // 即使日程库暂不可写，总开关仍已关闭。
      }
    }
    if (_disposed || generation != _generation) return;
    await _refreshSnapshot(generation);
  }

  Future<void> setDomainEnabled(SyncDomain domain, bool enabled) async {
    if (!isOpened) return;
    final generation = _generation;
    await _backend.setDomainEnabled(domain, enabled);
    if (domain == SyncDomain.agenda && !enabled) {
      try {
        await _agenda?.call()?.disableSync();
      } on Object {}
    }
    if (_disposed || generation != _generation) return;
    await _refreshSnapshot(generation);
  }

  Future<void> setSyncThemeMode(bool enabled) async {
    if (!isOpened) return;
    await _backend.setKv(
      SyncDomain.preferences,
      _syncThemeModeKey,
      enabled ? 'true' : 'false',
      _nowMs(),
    );
    await _refreshSnapshot(_generation);
    _scheduleDomainPush(SyncDomain.preferences);
  }

  Future<void> unlockVault(String passphrase, {String? vaultId}) async {
    if (!isOpened) {
      throw const CloudSyncError(code: 'inactive', message: '同步服务尚未就绪');
    }
    final generation = _generation;
    final rvk = await _backend.unlockVault(passphrase, vaultId: vaultId);
    if (_disposed || generation != _generation) return;
    await _cacheRvk(rvk);
    await _refreshSnapshot(generation);
  }

  /// 锁定本机保险库：立即清除内存与 OS 安全存储中的 RVK 缓存。
  Future<void> lockLocalVault() async {
    _rvkBase64 = null;
    try {
      await _vaultKeyStore?.call()?.clear();
    } on Object {
      // 删除失败仍确保内存态已锁定。
    }
    if (!_disposed) {
      _emit(_snapshot.copyWith(vaultUnlocked: false));
    }
  }

  Future<int> changePassphrase(String newPassphrase) async {
    final rvk = _rvkBase64;
    if (!isOpened || rvk == null) {
      throw const CloudSyncError(code: 'vault_locked', message: '请先解锁同步保险库');
    }
    final version = await _backend.changePassphrase(rvk, newPassphrase);
    await _refreshSnapshot(_generation);
    return version;
  }

  Future<void> resetVault(String newPassphrase) async {
    if (!isOpened) {
      throw const CloudSyncError(code: 'inactive', message: '同步服务尚未就绪');
    }
    final generation = _generation;
    final rvk = await _backend.resetVault(newPassphrase, _nowMs());
    if (_disposed || generation != _generation) return;
    await _cacheRvk(rvk);
    await _refreshSnapshot(generation);
  }

  String generateRecoveryPassphrase() => _backend.generateRecoveryPassphrase();

  Future<void> _cacheRvk(String rvk) async {
    _rvkBase64 = rvk;
    await _vaultKeyStore?.call()?.write(rvk);
    if (!_disposed) {
      _emit(_snapshot.copyWith(vaultUnlocked: true));
    }
  }

  /// 探测云端是否已存在其他设备的同步数据（供新机首次登录恢复横幅使用）。
  Future<CloudSyncPresence?> detectCloudSyncPresence({
    bool onlyOnce = false,
  }) async {
    if (!isOpened) return null;
    if (onlyOnce && _presenceProbed) return _snapshot.detectedCloudPresence;
    _presenceProbed = true;
    final generation = _generation;
    try {
      final presence = await _backend.detectPresence();
      if (_disposed || generation != _generation) return null;
      _emit(_snapshot.copyWith(detectedCloudPresence: presence));
      return presence;
    } on Object {
      return null;
    }
  }

  /// 写入偏好到 Rust SQLite 并触发 5s 防抖推送。
  Future<void> setPreference(String key, Object? value) async {
    if (!isOpened) return;
    final json = value == null ? null : jsonEncode(value);
    await _backend.setKv(SyncDomain.preferences, key, json, _nowMs());
    if (_snapshot.masterEnabled) {
      _scheduleDomainPush(SyncDomain.preferences);
    }
  }

  Future<String?> getPreferenceJson(String key) async {
    if (!isOpened) return null;
    return (await _backend.getKv(SyncDomain.preferences, key))?.valueJson;
  }

  /// 写入隐私偏好（`cgyy_defaults` / `mail_aliases`）并触发 5s 防抖推送。
  Future<void> setPrivatePreference(String key, Object? value) async {
    if (!isOpened) return;
    final json = value == null ? null : jsonEncode(value);
    await _backend.setKv(SyncDomain.privatePreferences, key, json, _nowMs());
    if (_snapshot.masterEnabled) {
      _scheduleDomainPush(SyncDomain.privatePreferences);
    }
  }

  /// 记录安全存储中的密钥已变更（`mail_password` / `ai_api_key.<uuid>`），触发 5s 防抖推送。
  Future<void> notifySecretChanged(String key, {required bool present}) async {
    if (!isOpened) return;
    await _backend.recordSecretChanged(key, present, _nowMs());
    if (_snapshot.masterEnabled && _rvkBase64 != null) {
      _scheduleDomainPush(SyncDomain.secretsVault);
    }
  }

  /// AI 个人记忆修改后 5s 防抖推送。
  void scheduleAiMemoriesPush() {
    if (!isOpened || !_snapshot.masterEnabled || _rvkBase64 == null) return;
    _scheduleDomainPush(SyncDomain.aiMemory);
  }

  /// AI 对话历史空闲 30s 防抖推送。
  void scheduleAiHistoryPush() {
    if (!isOpened || !_snapshot.masterEnabled || _rvkBase64 == null) return;
    final generation = _generation;
    _dirtyDomains.add(SyncDomain.aiHistory);
    _aiHistoryTimer?.cancel();
    _aiHistoryTimer = Timer(_aiHistoryDebounceDuration, () {
      _aiHistoryTimer = null;
      if (_disposed || generation != _generation || !_snapshot.masterEnabled) {
        return;
      }
      unawaited(flushAiHistoryPush());
    });
  }

  /// 离开对话页或手动触发时立即推送 AI 对话历史。
  Future<void> flushAiHistoryPush() async {
    _aiHistoryTimer?.cancel();
    _aiHistoryTimer = null;
    if (!isOpened || !_snapshot.masterEnabled || _rvkBase64 == null) return;
    _dirtyDomains.remove(SyncDomain.aiHistory);
    await _runDomain(SyncDomain.aiHistory, push: true);
  }

  /// 打开某段对话时按需拉取缺失的加密分块。
  Future<int> fetchConversationChunks(String conversationId) async {
    final rvk = _rvkBase64;
    if (!isOpened || !_snapshot.masterEnabled || rvk == null) return 0;
    try {
      return await _backend.fetchAiConversationChunks(
        rvkBase64: rvk,
        conversationId: conversationId,
      );
    } on Object {
      return 0;
    }
  }

  void _scheduleDomainPush(SyncDomain domain) {
    final generation = _generation;
    _dirtyDomains.add(domain);
    _debounceTimers[domain]?.cancel();
    _debounceTimers[domain] = Timer(_debounceDuration, () {
      _debounceTimers.remove(domain);
      if (_disposed || generation != _generation || !_snapshot.masterEnabled) {
        return;
      }
      // 结果未知状态绝不自动重试。
      if (_snapshot.domains[domain]?.status == SyncStatus.outcomeUnknown) {
        return;
      }
      _dirtyDomains.remove(domain);
      unawaited(_runDomain(domain, push: true));
    });
  }

  /// App 启动完成或切回前台（冷却 ≥ 3 分钟）后台静默全量 Pull。
  Future<void> onAppResumed() async {
    if (!isOpened || !_snapshot.masterEnabled) return;
    final last = _snapshot.lastSuccessfulSyncAt;
    if (last != null) {
      final elapsedMs = _nowMs() - last;
      if (elapsedMs < _resumeCooldown.inMilliseconds) return;
    }
    await pullAll(background: true);
  }

  /// 启动登录完成后的后台自动动作：开启同步则全量拉取，未开启则一次性静默探测云端数据。
  Future<void> onSessionReady() async {
    if (!isOpened) return;
    if (_snapshot.masterEnabled) {
      await pullAll(background: true);
    } else {
      await detectCloudSyncPresence(onlyOnce: true);
    }
  }

  /// 网络恢复时补跑一次 Pull，并对仍有待推修改且非 `outcomeUnknown` 的域补跑 Push。
  Future<void> onNetworkRestored() async {
    if (!isOpened || !_snapshot.masterEnabled) return;
    await pullAll(background: true);
    for (final domain in SyncDomain.values) {
      final summary = _snapshot.domains[domain];
      if (summary == null || !summary.enabled) continue;
      if (summary.status == SyncStatus.outcomeUnknown) continue;
      if (summary.pendingCount > 0 || _dirtyDomains.contains(domain)) {
        if (domain.requiresVault && _rvkBase64 == null) continue;
        _dirtyDomains.remove(domain);
        await _runDomain(domain, push: true);
      }
    }
  }

  /// 全量拉取所有已启用域（各域局部失败互不连坐）。
  Future<void> pullAll({bool background = false}) => _enqueue(() async {
    if (!isOpened || !_snapshot.masterEnabled) return;
    final generation = _generation;
    Object? firstError;
    if (!background) {
      _emit(_snapshot.copyWith(busy: true, clearLastError: true));
    }
    try {
      for (final domain in SyncDomain.values) {
        if (_disposed || generation != _generation) return;
        final summary = _snapshot.domains[domain];
        if (summary != null && !summary.enabled) continue;
        if (domain.requiresVault && _rvkBase64 == null) continue;
        try {
          await _executeDomain(domain, push: false, forceRepublish: false);
        } on Object catch (error) {
          firstError ??= error;
        }
      }
      if (!_disposed && generation == _generation) {
        await _refreshSnapshot(generation);
        if (firstError != null && !background) {
          _emit(_snapshot.copyWith(lastError: firstError));
        }
      }
    } finally {
      if (!_disposed && generation == _generation && !background) {
        _emit(_snapshot.copyWith(busy: false, activePhase: SyncPhase.idle));
      }
    }
  });

  /// 同步全部已启用域（先拉取，再推送）。
  Future<void> syncAll({bool forcePush = false}) => _enqueue(() async {
    if (!isOpened || !_snapshot.masterEnabled) return;
    final generation = _generation;
    Object? firstError;
    _emit(_snapshot.copyWith(busy: true, clearLastError: true));
    try {
      for (final domain in SyncDomain.values) {
        if (_disposed || generation != _generation) return;
        final summary = _snapshot.domains[domain];
        if (summary != null && !summary.enabled) continue;
        if (domain.requiresVault && _rvkBase64 == null) continue;
        if (summary?.status == SyncStatus.outcomeUnknown && !forcePush) {
          continue;
        }
        try {
          await _executeDomain(domain, push: false, forceRepublish: false);
          if (forcePush || (_snapshot.domains[domain]?.pendingCount ?? 0) > 0) {
            await _executeDomain(domain, push: true, forceRepublish: false);
          }
        } on Object catch (error) {
          firstError ??= error;
        }
      }
      if (!_disposed && generation == _generation) {
        await _refreshSnapshot(generation);
        if (firstError != null) {
          _emit(_snapshot.copyWith(lastError: firstError));
        }
      }
    } finally {
      if (!_disposed && generation == _generation) {
        _emit(_snapshot.copyWith(busy: false, activePhase: SyncPhase.idle));
      }
    }
  });

  Future<void> pushDomain(SyncDomain domain, {bool forceRepublish = false}) =>
      _runDomain(domain, push: true, forceRepublish: forceRepublish);

  Future<void> _runDomain(
    SyncDomain domain, {
    required bool push,
    bool forceRepublish = false,
  }) => _enqueue(() async {
    if (!isOpened || !_snapshot.masterEnabled) return;
    if (domain.requiresVault && _rvkBase64 == null) return;
    if (push &&
        !forceRepublish &&
        _snapshot.domains[domain]?.status == SyncStatus.outcomeUnknown) {
      return;
    }
    try {
      await _executeDomain(domain, push: push, forceRepublish: forceRepublish);
    } on Object catch (error) {
      if (!_disposed) _emit(_snapshot.copyWith(lastError: error));
    } finally {
      if (!_disposed) {
        await _refreshSnapshot(_generation);
      }
    }
  });

  Future<void> _executeDomain(
    SyncDomain domain, {
    required bool push,
    required bool forceRepublish,
  }) async {
    final now = _nowMs();
    Future<void> runOnce() async {
      switch (domain) {
        case SyncDomain.agenda:
          final agenda = _agenda?.call();
          if (agenda == null || !agenda.supportsSync || !agenda.syncEnabled) {
            return;
          }
          if (forceRepublish) {
            await agenda.forceRepublish(_agendaNow());
          } else {
            await agenda.sync(
              push ? AgendaSyncAction.push : AgendaSyncAction.pull,
              _agendaNow(),
            );
          }
        case SyncDomain.preferences:
          final summary = await _backend.syncPreferences(
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
          _updateDomainSummary(summary);
          if (!push) {
            await _applyRemotePreferences();
          }
        case SyncDomain.privatePreferences:
          final summary = await _backend.syncPrivatePreferences(
            rvkBase64: _rvkBase64!,
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
          _updateDomainSummary(summary);
          if (!push) {
            await _applyRemotePrivatePreferences();
          }
        case SyncDomain.importedSchedules:
          final summary = await _backend.syncImportedSchedules(
            rvkBase64: _rvkBase64!,
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
          _updateDomainSummary(summary);
        case SyncDomain.aiMemory:
          final summary = await _backend.syncAiMemories(
            rvkBase64: _rvkBase64!,
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
          _updateDomainSummary(summary);
        case SyncDomain.aiHistory:
          final summary = await _backend.syncAiHistory(
            rvkBase64: _rvkBase64!,
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
          _updateDomainSummary(summary);
        case SyncDomain.secretsVault:
          await _syncSecretsVault(
            push: push,
            forceRepublish: forceRepublish,
            nowMs: now,
          );
      }
    }

    try {
      await runOnce();
    } on CloudSyncError catch (error) {
      if (error.authRequired && _recoverAuth != null && !_disposed) {
        final recovered = await _recoverAuth();
        if (recovered && !_disposed) {
          await runOnce();
          return;
        }
      }
      rethrow;
    }
  }

  Future<void> _applyRemotePreferences() async {
    final entries = await _backend.listKv(SyncDomain.preferences);
    final applied = <String, String?>{};
    final templates = <String, Map<String, Object?>>{};
    final deletedTemplateIds = <String>{};
    for (final entry in entries) {
      if (entry.key.startsWith(_aiTemplatePrefix)) {
        final id = entry.key.substring(_aiTemplatePrefix.length);
        if (entry.valueJson == null) {
          deletedTemplateIds.add(id);
        } else {
          try {
            final decoded = jsonDecode(entry.valueJson!);
            if (decoded is Map<String, Object?>) {
              templates[id] = decoded;
            }
          } on FormatException {
            // 忽略损坏单条模板。
          }
        }
      } else {
        applied[entry.key] = entry.valueJson;
      }
    }
    if (applied.isNotEmpty) {
      _onRemotePreferencesApplied?.call(applied);
    }
    if (templates.isNotEmpty || deletedTemplateIds.isNotEmpty) {
      final profileStore = _aiProfiles?.call();
      if (profileStore != null) {
        try {
          await profileStore.applySyncedProfiles(
            templates: templates,
            apiKeys: const {},
            deletedIds: deletedTemplateIds,
          );
        } on Object {
          // 安全存储暂不可写时不阻断其他偏好合入。
        }
      }
    }
  }

  Future<void> _applyRemotePrivatePreferences() async {
    final entries = await _backend.listKv(SyncDomain.privatePreferences);
    final applied = <String, String?>{
      for (final e in entries) e.key: e.valueJson,
    };
    if (applied.isNotEmpty) {
      _onRemotePrivatePreferencesApplied?.call(applied);
    }
    final aliasJson = applied[_mailAliasesKey];
    if (aliasJson != null) {
      try {
        final decoded = jsonDecode(aliasJson);
        if (decoded is List) {
          final aliases = decoded.whereType<String>().toList(growable: false);
          final mailStore = _mailCredentials?.call();
          if (mailStore != null && await mailStore.read() != null) {
            await mailStore.updateAliases(aliases);
          }
        }
      } on Object {
        // 邮箱凭据暂未绑定或安全存储不可写时跳过。
      }
    }
  }

  Future<void> _syncSecretsVault({
    required bool push,
    required bool forceRepublish,
    required int nowMs,
  }) async {
    final localSecrets = <String, String>{};
    final mailStore = _mailCredentials?.call();
    if (mailStore != null) {
      try {
        final encoded = await mailStore.encodeForSync();
        if (encoded != null) {
          localSecrets[_mailPasswordKey] = encoded;
        }
      } on Object {}
    }
    final profileStore = _aiProfiles?.call();
    if (profileStore != null) {
      try {
        for (final profile in await profileStore.load()) {
          if (profile.apiKey.trim().isNotEmpty) {
            localSecrets['$_aiApiKeyPrefix${profile.id}'] = profile.apiKey;
          }
        }
      } on Object {}
    }

    final outcome = await _backend.syncSecretsVault(
      rvkBase64: _rvkBase64!,
      localSecrets: localSecrets,
      push: push,
      forceRepublish: forceRepublish,
      nowMs: nowMs,
    );
    _updateDomainSummary(outcome.summary);

    final toStore = outcome.secretsToStore;
    final toDelete = outcome.keysToDelete;
    if (toStore.isEmpty && toDelete.isEmpty) {
      return;
    }

    // 关键安全闭环：先写入 OS 安全存储全部成功，再调用 confirmSecretsApplied(tokenId)！
    var appliedAll = true;
    try {
      if (toStore[_mailPasswordKey] case final mailJson?
          when mailStore != null) {
        List<String>? aliases;
        try {
          final aliasEntry = await _backend.getKv(
            SyncDomain.privatePreferences,
            _mailAliasesKey,
          );
          if (aliasEntry?.valueJson case final raw?) {
            final decoded = jsonDecode(raw);
            if (decoded is List) {
              aliases = decoded.whereType<String>().toList(growable: false);
            }
          }
        } on Object {}
        await mailStore.restoreFromSync(mailJson, aliases: aliases);
      } else if (toDelete.contains(_mailPasswordKey) && mailStore != null) {
        await mailStore.clear();
      }

      if (profileStore != null) {
        final apiKeys = <String, String>{};
        final deletedIds = <String>{};
        for (final entry in toStore.entries) {
          if (entry.key.startsWith(_aiApiKeyPrefix)) {
            apiKeys[entry.key.substring(_aiApiKeyPrefix.length)] = entry.value;
          }
        }
        for (final key in toDelete) {
          if (key.startsWith(_aiApiKeyPrefix)) {
            deletedIds.add(key.substring(_aiApiKeyPrefix.length));
          }
        }
        if (apiKeys.isNotEmpty || deletedIds.isNotEmpty) {
          final templateEntries = await _backend.listKv(SyncDomain.preferences);
          final templates = <String, Map<String, Object?>>{};
          for (final entry in templateEntries) {
            if (entry.key.startsWith(_aiTemplatePrefix) &&
                entry.valueJson != null) {
              final id = entry.key.substring(_aiTemplatePrefix.length);
              try {
                final decoded = jsonDecode(entry.valueJson!);
                if (decoded is Map<String, Object?>) {
                  templates[id] = decoded;
                }
              } on FormatException {}
            }
          }
          await profileStore.applySyncedProfiles(
            templates: templates,
            apiKeys: apiKeys,
            deletedIds: deletedIds,
          );
        }
      }
    } on Object {
      appliedAll = false;
      rethrow;
    }

    final tokenId = outcome.applyTokenId;
    if (appliedAll && tokenId != null) {
      await _backend.confirmSecretsApplied(tokenId);
    }
  }

  void _updateDomainSummary(SyncDomainSummary summary) {
    final nextDomains = Map<SyncDomain, SyncDomainSummary>.of(_snapshot.domains)
      ..[summary.domain] = summary;
    _emit(
      _snapshot.copyWith(
        domains: Map.unmodifiable(nextDomains),
        lastSuccessfulSyncAt: _latestSyncTime(nextDomains.values),
      ),
    );
  }

  Future<void> _enqueue(Future<void> Function() task) {
    final next = _serialTail.then((_) => task());
    _serialTail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void _cancelAllTimers() {
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
    _aiHistoryTimer?.cancel();
    _aiHistoryTimer = null;
    _dirtyDomains.clear();
  }

  Future<void> clearLocalData() async {
    _cancelAllTimers();
    await lockLocalVault();
    if (isOpened) {
      await _backend.clearLocalData();
      await _refreshSnapshot(_generation);
    }
  }

  /// 登出/切号清理：递增代次、取消全部计时器/订阅、销毁 RVK 缓存。
  Future<void> handleLogout() async {
    _generation++;
    _cancelAllTimers();
    final sub = _eventSub;
    _eventSub = null;
    await sub?.cancel();
    await lockLocalVault();
    _accountId = null;
    try {
      await _backend.deactivate();
    } on Object {}
    if (!_disposed) {
      _emit(const CloudSyncSnapshot());
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _cancelAllTimers();
    unawaited(_eventSub?.cancel());
    _eventSub = null;
    _rvkBase64 = null;
    unawaited(_backend.deactivate().then<void>((_) {}, onError: (Object _) {}));
    super.dispose();
  }
}
