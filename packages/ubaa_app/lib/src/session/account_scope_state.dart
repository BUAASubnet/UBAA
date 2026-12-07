import 'dart:async';

import 'package:ubaa_platform/shared_accounts.dart';

import '../bridge/bridge_adapter.dart';
import '../store/resource_store.dart';

/// 单个已登录账号的生命周期作用域；退出或换号时整包销毁，确保零跨账号泄漏。
final class AccountSessionScope {
  AccountSessionScope({
    required this.generation,
    required this.account,
    required this.client,
    required this.store,
    this.autoLoginAllowed = true,
    this.sharedSnapshot,
  });

  final int generation;
  final LocalAccount account;
  final BridgeSessionClient client;
  final ResourceStore store;
  final bool autoLoginAllowed;
  final LocalAccountSnapshot? sharedSnapshot;

  StreamSubscription<AppBridgeEvent>? eventSubscription;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  Future<void> dispose({
    bool disposeClient = true,
    Future<void> Function()? beforeDisposeClient,
  }) async {
    if (_disposed) return;
    _disposed = true;
    final sub = eventSubscription;
    eventSubscription = null;
    store.resetAll();
    store.attachClient(null);
    try {
      if (beforeDisposeClient != null) {
        try {
          await beforeDisposeClient();
        } on Object {}
      }
      if (disposeClient) {
        try {
          await client.dispose();
        } on Object {}
      }
    } finally {
      await sub?.cancel();
    }
  }
}
