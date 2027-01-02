import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, DiagnosticOperation;
import '../controller/diagnostic_calls.dart';
import 'package:ubaa_app/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/cloud_sync/live_cloud_sync_backend.dart';
import '../bridge/live_bridge_adapter.dart';
import '../services/assistant.dart';
import '../services/cloud_sync.dart';
import '../store/resource_store.dart';
import 'app_session_reads.dart';
import 'app_session_writes.dart';

final class AuthenticatedSession with AppSessionWrites, AppSessionReads {
  AuthenticatedSession({
    required this.accountKey,
    required this.offline,
    required this.account,
    required this.client,
    required this.store,
    this.autoLoginAllowed = true,

    AccountAssistant? assistant,
    required this.accounts,
    this.clearMailTemp,
    AccountAssistant Function(AiProfileStore)? createAssistant,
    void Function()? onAssistantChanged,
  }) : _createAssistant = createAssistant,
       _onAssistantChanged = onAssistantChanged {
    _assistant.value = assistant;
    if (assistant != null) _enabled = true;
    _bindProfiles();
  }

  static int _nextId = 0;
  final int sessionId = ++_nextId;
  final String accountKey;
  @override
  final ValueListenable<bool> offline;
  bool _stopping = false;
  @override
  bool get isActive => !_stopping && !_disposed;
  void checkCurrent() {
    if (!isActive) {
      throw const BackendException(
        UbaaErrorCode.operationConflict,
        clientDisposed: true,
      );
    }
  }

  @override
  BridgeSessionClient requireActiveWriteClient() {
    checkCurrent();
    return client;
  }

  @override
  ResourceStore get writeStore => store;
  @override
  LocalDiagnostics get diagnostics => store.diagnostics;
  @override
  void reportSchoolError(UiError issue) {
    if (isActive) store.onUpdateRequired?.call(issue);
  }

  final mutationEpoch = ValueNotifier<int>(0);
  final backgroundGrantRevision = ValueNotifier<int>(0);
  final featureMutations = <FeatureId, int>{};
  final scheduleImportProgress = ValueNotifier<ScheduleImportProgress?>(null);
  final evaluationSubmitProgress = ValueNotifier<EvaluationSubmitProgress?>(
    null,
  );
  @override
  void markMutationCommitted(FeatureId? feature) {
    if (!isActive || feature == null) return;
    featureMutations.update(feature, (epoch) => epoch + 1, ifAbsent: () => 1);
    mutationEpoch.value++;
  }

  @override
  AgendaBackend? get agendaBackend =>
      accounts.ephemeral ? null : client.agendaBackend;

  AgendaService? _agenda;
  AgendaService? get agenda {
    if (!isActive) return null;
    if (accounts.ephemeral) return null;
    if (_agenda != null) return _agenda;
    final backend = agendaBackend;
    return backend == null
        ? null
        : _agenda = AgendaService(
            backend,
            syncDebounce: const Duration(seconds: 5),
          );
  }

  CloudSyncService? _cloudSync;
  CloudSyncService? get cloudSync {
    if (!isActive) return null;
    if (accounts.ephemeral) return null;
    if (_cloudSync != null) return _cloudSync;
    final backend = client.cloudSyncBackend;
    if (backend == null) return null;
    if (backend is LiveCloudSyncBackend) {
      backend.attachAiHistoryOpener(
        () async => await assistant?.openHistoryForSync(),
      );
    }
    return _cloudSync = CloudSyncService(
      backend,
      secrets: () => _mailCredentials,
      agenda: () => _agenda,
      aiProfiles: () => _profiles,
      onRemoteMailChanged: _applyRemoteMailCredential,
      recoverAuth: () async {
        final bhpan = client.bhpan;
        if (bhpan == null) return false;
        try {
          await bhpan.recoverAuth();
          return true;
        } on Object {
          return false;
        }
      },
    );
  }

  LocalAccount account;
  final Future<void> Function()? clearMailTemp;
  Future<void> Function()? onRevokeSso;
  int get authGeneration => accounts.secrets.authGeneration;
  final AccountAssistant Function(AiProfileStore)? _createAssistant;
  final void Function()? _onAssistantChanged;
  final _assistant = ValueNotifier<AccountAssistant?>(null);
  AccountAssistant? get assistant => _assistant.value;
  ValueListenable<AccountAssistant?> get assistantListenable => _assistant;
  @override
  final BridgeSessionClient client;
  @override
  final ResourceStore store;
  bool autoLoginAllowed;
  final LocalAccountStore accounts;
  late final int sessionEpoch;
  Future<void> rejectPassword({String? attempted}) async {
    if (!isActive || sessionEpoch != accounts.sessionEpoch) return;
    try {
      await accounts.rejectPassword(
        account.id,
        attempted: attempted,
        onRejected: () => autoLoginAllowed = false,
      );
    } on Object catch (error, stack) {
      diagnostics.capture(
        DiagnosticOperation.reauthentication,
        error,
        stack,
        background: true,
      );
    }
  }

  bool reauthenticatingInPlace = false;
  String? deferredInvalidationReason;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  AiProfileStore? _profiles;
  AccountSecretBox? _mailCredentials;
  ({int bindingEpoch, String email, String password})? _activeCoreMail;

  Future<MailBindingStatus?>? _mailRestore;
  bool? _enabled;
  bool _explicitlyDisabled = false;
  int _switchRevision = 0;
  Future<void> _switchWrites = Future<void>.value();
  AiProfileStore get profiles =>
      _profiles ?? (throw const SecureMaterialException());
  AccountSecretBox? get mailCredentials => _mailCredentials;

  bool get canManageAssistant => isActive && _profiles != null;
  bool get assistantExplicitlyDisabled => _explicitlyDisabled;

  void _bindProfiles() {
    sessionEpoch = accounts.sessionEpoch;
    _profiles = accounts.ephemeral ? null : accounts.profiles;
    _mailCredentials = accounts.secrets;
  }

  @override
  void markBackgroundGrantDirty() {
    if (!isActive || _disposed) return;
    backgroundGrantRevision.value++;
  }

  int? get activeMailBindingEpoch => _activeCoreMail?.bindingEpoch;

  void recordCoreMailBinding(
    MailBindingStatus status, {
    required String email,
    required String password,
  }) {
    if (!isActive) return;
    _activeCoreMail = (
      bindingEpoch: status.bindingEpoch,
      email: email,
      password: password,
    );
    markBackgroundGrantDirty();
  }

  void clearCoreMailBinding() {
    _activeCoreMail = null;
    markBackgroundGrantDirty();
  }

  Future<void> _applyRemoteMailCredential(MailCredential? credential) async {
    if (credential == null && isActive) await clearMailTemp?.call();
    final mailService = client.mail;
    if (mailService == null || !isActive) return;
    try {
      if (credential == null) {
        await mailService.clearCredential();
        if (isActive) {
          _activeCoreMail = null;
          markBackgroundGrantDirty();
        }
      } else {
        final status = await mailService.setCredential(
          email: credential.email,
          password: credential.password,
          aliases: credential.aliases,
        );
        if (isActive) {
          _activeCoreMail = (
            bindingEpoch: status.bindingEpoch,
            email: credential.email,
            password: credential.password,
          );
          markBackgroundGrantDirty();
        }
      }
    } on Object {
      // 远端邮箱凭据已持久化，内存态同步失败不阻断其他同步域确认。
    }
  }

  /// 仅当失败发生在当前生效的 `bindingEpoch` 且本机存储仍为该旧密码时才清理，
  /// 防止云端刚轮换的新密码被旧请求失败误删并推送墓碑；
  /// 同时兼容 Core 在真实 IMAP `AUTHENTICATIONFAILED` 后先清空内存绑定并推进代次的时序。
  Future<void> clearStoredMailIfStale({int? failedBindingEpoch}) async {
    final store = _mailCredentials;
    final mailService = client.mail;
    if (store == null || mailService == null || !isActive) return;
    try {
      final current = await mailService.bindingStatus();
      if (!isActive || !identical(store, _mailCredentials)) return;
      if (failedBindingEpoch != null &&
          current.bound &&
          current.bindingEpoch != failedBindingEpoch) {
        return;
      }
      final tracked = _activeCoreMail;
      if (failedBindingEpoch != null &&
          tracked != null &&
          tracked.bindingEpoch != failedBindingEpoch) {
        return;
      }
      if (failedBindingEpoch != null &&
          !current.bound &&
          tracked == null &&
          current.bindingEpoch <= failedBindingEpoch) {
        return;
      }
      final cleared = await store.clearMailIfMatches(
        email: tracked?.email,
        password: tracked?.password,
      );
      if (!isActive || !identical(store, _mailCredentials)) return;
      if (cleared) {
        _activeCoreMail = null;
        await clearMailTemp?.call();
        if (!isActive) return;
        try {
          await mailService.clearCredential();
        } on Object {
          // 忽略内存清理异常，避免覆盖本地凭据清理结果。
        }
        markBackgroundGrantDirty();
        return;
      }
      final newer = await store.readMail();
      if (newer != null && isActive && identical(store, _mailCredentials)) {
        final status = await mailService.setCredential(
          email: newer.email,
          password: newer.password,
          aliases: newer.aliases,
        );
        if (isActive) {
          _activeCoreMail = (
            bindingEpoch: status.bindingEpoch,
            email: newer.email,
            password: newer.password,
          );
          markBackgroundGrantDirty();
        }
      }
    } on Object {
      // 失效凭据本地清理尽力执行，避免下次进入自动复活旧密码。
    }
  }

  /// 会话初始化/账号恢复时按需将安全存储中的专用密码恢复到 Core 内存（冷启动不清离线快照）。
  Future<MailBindingStatus?> restoreMailCredential() {
    final pending = _mailRestore;
    if (pending != null) return pending;
    final task = _restoreMailCredentialInner();
    _mailRestore = task;
    return task.whenComplete(() {
      if (identical(_mailRestore, task)) _mailRestore = null;
    });
  }

  Future<MailBindingStatus?> _restoreMailCredentialInner() async {
    final store = _mailCredentials;
    final mailService = client.mail;
    if (store == null || mailService == null || !isActive) return null;
    try {
      final current = await mailService.bindingStatus();
      if (!isActive) return null;
      if (current.bound) return current;
      final saved = await store.readMail();
      if (saved == null || !isActive || !identical(store, _mailCredentials)) {
        return current;
      }
      final status = await mailService.setCredential(
        email: saved.email,
        password: saved.password,
        aliases: saved.aliases,
      );
      if (isActive && identical(store, _mailCredentials)) {
        _activeCoreMail = (
          bindingEpoch: status.bindingEpoch,
          email: saved.email,
          password: saved.password,
        );
      }
      return status;
    } on Object {
      // 邮箱凭据读取或恢复失败不影响校园登录与离线基线。
      return null;
    }
  }

  /// 安全存储恢复后仍可补建。助手偏好读取失败不影响校园登录。
  Future<void> restoreAssistant() async {
    final store = _profiles;
    if (_enabled != null || store == null || !isActive) return;
    try {
      final preference = await store.assistantPreference();
      if (!isActive || !identical(store, _profiles) || _enabled != null) return;
      _enabled = preference.enabled;
      _explicitlyDisabled = preference.explicitlyDisabled;
      _replaceAssistant();
    } on SecureMaterialException {
      // 无法确认原许可时保持关闭，仍可在设置中清理本机数据。
    }
  }

  Future<void> setAssistantEnabled(bool enabled) async {
    if (!isActive) throw const LocalAccountConflict();
    final store = profiles;
    final revision = ++_switchRevision;
    // 材料锁只保证互斥，不保证取锁顺序。按选择顺序写入，单次失败只返回给本次调用。
    final write = _switchWrites.then((_) => store.setAssistantEnabled(enabled));
    _switchWrites = write.catchError((Object _) {});
    // 关闭先使在途任务失效，开启则在本机选择保存成功后才装配服务。
    if (!enabled) {
      _enabled = false;
      _explicitlyDisabled = true;
      _replaceAssistant();
    }
    await trackWrite(write);
    if (!isActive || !identical(store, _profiles)) {
      throw const LocalAccountConflict();
    }
    if (enabled && revision == _switchRevision && assistant == null) {
      _enabled = true;
      _explicitlyDisabled = false;
      _replaceAssistant();
    }
  }

  AccountAssistant? _buildAssistant() {
    final profiles = _profiles;
    if (_enabled != true || profiles == null) return null;
    final previous = assistant;
    if (previous == null) return _createAssistant?.call(profiles);
    return AccountAssistant(
      profiles,
      configDir: previous.configDir,
      campus: previous.campus,
      resources: previous.resources,
      business: previous.business,
      open: previous.open,
      openAgent: previous.openAgent,
      models: previous.models,
      openHistory: previous.openHistory,
      openMemories: previous.openMemories,
      onMemoriesChanged: previous.onMemoriesChanged,
      onHistoryChanged: previous.onHistoryChanged,
      onFlushHistory: previous.onFlushHistory,
      onFetchConversationChunks: previous.onFetchConversationChunks,
    );
  }

  /// 同号重认证保留宿主能力，旧请求和授权不能沿用新快照。
  void rebindAfterReauth({AiTaskAuthentication? task}) {
    checkCurrent();
    final next = authGeneration + 1;
    client.bindAccountGeneration(
      generation: next,
      retainSession: !accounts.ephemeral,
      expectedUsername: account.username,
    );
    accounts.secrets.authGeneration = next;
    if (client case final LiveBridgeSessionClient live) {
      accounts.refreshDatabaseAuthorization(live.agentClient);
    }
    _replaceAssistant(task: task);
  }

  void _replaceAssistant({AiTaskAuthentication? task}) {
    final next = _buildAssistant();
    final previous = assistant;
    if (task != null && next != null) {
      previous?.completeTaskAuthentication(task, next);
    }
    if (previous != null) {
      previous.dispose();
      _trackAssistantClose(previous.close());
    }
    _assistant.value = next;
    _onAssistantChanged?.call();
  }

  AccountAssistant? _retiringAssistant;
  final _closingAssistants = <Future<void>>{};

  void _trackAssistantClose(Future<void> closing) {
    late final Future<void> tracked;
    tracked = closing
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _closingAssistants.remove(tracked));
    _closingAssistants.add(tracked);
    unawaited(tracked);
  }

  void stop() {
    if (_stopping) return;
    _stopping = true;
    store.stopAcceptingRequests();
    _agenda?.stopAcceptingRequests();
    unawaited(_cloudSync?.handleLogout() ?? Future<void>.value());
    _retiringAssistant = assistant?..stopAcceptingRequests();
    _assistant.value = null;
    _onAssistantChanged?.call();
  }

  Future<void>? _draining;
  Future<void> drain() => _draining ??= _drain();
  Future<void> _drain() async {
    store.stopRequests();
    _retiringAssistant?.cancelPending();
    await Future.wait([drainWrites(), ?_agenda?.pendingWrites]);
  }

  Future<bool> deactivateAgendaForLogout(String accountId) async {
    final agenda = _agenda;
    _agenda = null;
    final syncService = _cloudSync;
    _cloudSync = null;
    try {
      if (syncService != null) {
        await syncService.handleLogout();
        syncService.dispose();
      }
      final live = client is LiveBridgeSessionClient
          ? (client as LiveBridgeSessionClient).openAgendaBackend
          : null;
      if (live != null) {
        return await live.deactivateAndClose(expectedAccountId: accountId);
      }
      return false;
    } finally {
      await agenda?.dispose();
    }
  }

  Future<void> closeLocalAiHandles() async {
    final retiring = _retiringAssistant;
    _retiringAssistant = null;
    if (retiring != null) {
      _trackAssistantClose(retiring.close());
    }
    while (_closingAssistants.isNotEmpty) {
      await Future.wait(List.of(_closingAssistants));
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    stop();
    _disposed = true;
    try {
      await drain();
    } finally {
      try {
        await closeLocalAiHandles();
      } finally {
        _assistant.dispose();
        store.dispose();
        mutationEpoch.dispose();
        backgroundGrantRevision.dispose();
        scheduleImportProgress.dispose();
        evaluationSubmitProgress.dispose();
        try {
          final agenda = _agenda;
          _agenda = null;
          final syncService = _cloudSync;
          _cloudSync = null;
          syncService?.dispose();
          await agenda?.dispose();
        } finally {
          await _releaseClient();
        }
      }
    }
  }

  Future<void> _releaseClient() async {
    try {
      await client.dispose();
    } finally {
      await eventSubscription?.cancel();
    }
  }
}
