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
  }) : _assistant = assistant;

  final int generation;
  final LocalAccount account;
  AccountAssistant? _assistant;
  AccountAssistant? get assistant => _assistant;
  final BridgeSessionClient client;
  final ResourceStore store;
  bool autoLoginAllowed;
  LocalAccountSnapshot? sharedSnapshot;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// 只在原地重认证完成后替换助手。旧页面持有的服务和在途请求随旧快照失效。
  void rebindAfterReauth(SharedAccountBinding binding) {
    if (_disposed || binding.isRevocation || binding.account.id != account.id) {
      throw const LocalAccountConflict();
    }
    final previous = _assistant;
    if (previous != null) {
      previous.dispose();
      _assistant = AccountAssistant(
        AiProfileStore.fromBinding(binding),
        configDir: previous.configDir,
        campus: previous.campus,
        resources: previous.resources,
        syncClient: previous.syncClient,
        openSync: previous.openSync,
        records: previous.records,
        business: previous.business,
        open: previous.open,
        openHistory: previous.openHistory,
        openMemories: previous.openMemories,
        temporary: previous.temporary,
      );
    }
    sharedSnapshot = binding.snapshot;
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
