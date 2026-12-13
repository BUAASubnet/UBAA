import 'dart:async';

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
    _assistant = assistant ?? _buildAssistant(accounts, sharedSnapshot);
  }

  final int generation;
  final LocalAccount account;
  final AccountAssistant Function(AiProfileStore)? _createAssistant;
  final void Function()? _onAssistantChanged;
  AccountAssistant? _assistant;
  AccountAssistant? get assistant => _assistant;
  final BridgeSessionClient client;
  final ResourceStore store;
  bool autoLoginAllowed;
  LocalAccountSnapshot? sharedSnapshot;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  AccountAssistant? _buildAssistant(
    SecureLocalAccountStore? accounts,
    LocalAccountSnapshot? snapshot,
  ) {
    if (accounts == null ||
        !accounts.materials.isAvailable ||
        snapshot == null ||
        snapshot.state.account?.id != account.id) {
      return null;
    }
    final profiles = AiProfileStore.fromSnapshot(accounts, snapshot);
    final previous = _assistant;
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
      openHistory: previous.openHistory,
      openMemories: previous.openMemories,
      temporary: previous.temporary,
    );
  }

  /// 同号重认证保留宿主能力，旧请求和授权不能沿用新快照。
  void rebindAfterReauth(SharedAccountBinding binding) {
    if (_disposed || binding.isRevocation || binding.account.id != account.id) {
      throw const LocalAccountConflict();
    }
    final next = _buildAssistant(binding.accounts, binding.snapshot);
    _assistant?.dispose();
    sharedSnapshot = binding.snapshot;
    _assistant = next;
    _onAssistantChanged?.call();
  }

  Future<void> dispose({
    bool disposeClient = true,
    Future<void> Function()? beforeDisposeClient,
  }) async {
    if (_disposed) return;
    _disposed = true;
    assistant?.dispose();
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
