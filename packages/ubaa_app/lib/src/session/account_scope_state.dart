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
    this.assistant,
  });

  final int generation;
  final LocalAccount account;
  final AccountAssistant? assistant;
  final BridgeSessionClient client;
  final ResourceStore store;
  bool autoLoginAllowed;
  LocalAccountSnapshot? sharedSnapshot;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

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
