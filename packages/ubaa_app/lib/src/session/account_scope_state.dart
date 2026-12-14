import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show AiTaskAuthentication;
import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../store/resource_store.dart';
import '../services/assistant.dart';

/// 单个已登录账号的生命周期作用域；退出或换号时整包销毁，确保零跨账号泄漏。
final class AccountSessionScope {
  AccountSessionScope({
    required this.generation,
    required this.account,
    required this.client,
    required this.store,
    this.autoLoginAllowed = true,
    this.sharedSnapshot,
    AccountAssistant? assistant,
    SecureLocalAccountStore? accounts,
    AccountAssistant Function(AiProfileStore)? createAssistant,
    void Function()? onAssistantChanged,
  }) : _createAssistant = createAssistant,
       _onAssistantChanged = onAssistantChanged {
    _assistant.value = assistant;
    if (assistant != null) _enabled = true;
    _bindProfiles(accounts, sharedSnapshot);
  }

  final int generation;
  final LocalAccount account;
  final AccountAssistant Function(AiProfileStore)? _createAssistant;
  final void Function()? _onAssistantChanged;
  final _assistant = ValueNotifier<AccountAssistant?>(null);
  AccountAssistant? get assistant => _assistant.value;
  ValueListenable<AccountAssistant?> get assistantListenable => _assistant;
  final BridgeSessionClient client;
  final ResourceStore store;
  bool autoLoginAllowed;
  LocalAccountSnapshot? sharedSnapshot;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  AiProfileStore? _profiles;
  bool? _enabled;
  int _switchRevision = 0;
  Future<void> _switchWrites = Future<void>.value();
  AiProfileStore get profiles =>
      _profiles ?? (throw const SecureMaterialException());
  bool get canManageAssistant => !_disposed && _profiles != null;

  void _bindProfiles(
    SecureLocalAccountStore? accounts,
    LocalAccountSnapshot? snapshot,
  ) {
    _profiles =
        accounts != null &&
            accounts.materials.isAvailable &&
            snapshot != null &&
            snapshot.state.account?.id == account.id
        ? AiProfileStore.fromSnapshot(accounts, snapshot)
        : null;
  }

  /// 安全存储恢复后仍可补建。助手偏好读取失败不影响校园登录。
  Future<void> restoreAssistant() async {
    final store = _profiles;
    if (_enabled != null || store == null || _disposed) return;
    try {
      final enabled = await store.assistantEnabled();
      if (_disposed || !identical(store, _profiles) || _enabled != null) return;
      _enabled = enabled;
      _replaceAssistant();
    } on SecureMaterialException {
      // 无法确认原许可时保持关闭，仍可在设置中清理本机数据。
    }
  }

  Future<void> setAssistantEnabled(bool enabled) async {
    if (_disposed) throw const LocalAccountConflict();
    final store = profiles;
    final revision = ++_switchRevision;
    // 材料锁只保证互斥，不保证取锁顺序。按选择顺序写入，单次失败只返回给本次调用。
    final write = _switchWrites.then((_) => store.setAssistantEnabled(enabled));
    _switchWrites = write.catchError((Object _) {});
    // 关闭先使在途任务失效，开启则在本机选择保存成功后才装配服务。
    if (!enabled) {
      _enabled = false;
      _replaceAssistant();
    }
    await write;
    if (_disposed || !identical(store, _profiles)) {
      throw const LocalAccountConflict();
    }
    if (enabled && revision == _switchRevision && assistant == null) {
      _enabled = true;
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
      syncClient: previous.syncClient,
      openSync: previous.openSync,
      records: previous.records,
      business: previous.business,
      checkInput: previous.checkInput,
      open: previous.open,
      capture: previous.capture,
      openAgent: previous.openAgent,
      models: previous.models,
      openHistory: previous.openHistory,
      openMemories: previous.openMemories,
    );
  }

  /// 同号重认证保留宿主能力，旧请求和授权不能沿用新快照。
  void rebindAfterReauth(
    SharedAccountBinding binding, {
    AiTaskAuthentication? task,
  }) {
    if (_disposed || binding.isRevocation || binding.account.id != account.id) {
      throw const LocalAccountConflict();
    }
    final previous = assistant;
    if (task != null &&
        previous != null &&
        previous.waitingForAuthentication(task) &&
        sharedSnapshot?.state.generation == binding.generation) {
      previous.completeTaskAuthentication(task, previous);
      return;
    }
    sharedSnapshot = binding.snapshot;
    _bindProfiles(binding.accounts, binding.snapshot);
    _replaceAssistant(task: task);
  }

  void _replaceAssistant({AiTaskAuthentication? task}) {
    final next = _buildAssistant();
    if (task != null && next != null) {
      assistant?.completeTaskAuthentication(task, next);
    }
    assistant?.dispose();
    _assistant.value = next;
    _onAssistantChanged?.call();
  }

  Future<void> dispose({
    bool disposeClient = true,
    Future<void> Function()? beforeDisposeClient,
  }) async {
    if (_disposed) return;
    _disposed = true;
    assistant?.dispose();
    _assistant.value = null;
    _assistant.dispose();
    final sub = eventSubscription;
    eventSubscription = null;
    store.resetAll();
    store.attachClient(null);
    try {
      await beforeDisposeClient?.call();
    } finally {
      if (disposeClient) {
        try {
          await client.dispose();
        } on Object {
          // 原生资源释放失败时仍取消订阅。
        }
      }
      await sub?.cancel();
    }
  }
}
