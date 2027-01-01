import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';

import 'memory_stores.dart';

/// 在 tester.runAsync 中等待真实文件 I/O 引起的界面状态变化。
/// pumpAndSettle 只等待帧，后台文件请求尚未结束时可能提前返回。
/// 界面仍有持续动画时，可用 settle: false 在条件满足后立即返回。
Future<void> pumpRecoveryUntil(
  WidgetTester tester,
  bool Function() completed, {
  bool settle = true,
}) async {
  final watch = Stopwatch()..start();
  while (!completed()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      throw TestFailure('真实异步恢复未到达预期状态');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
    await tester.pump(const Duration(milliseconds: 16));
  }
  if (settle) {
    await tester.pumpAndSettle();
  }
}

Future<LocalAccountStore> savedAccounts() async {
  final accounts = MemoryLocalAccountStore();
  final account = await accounts.activate('fixture-user', 'fixture-password');
  await accounts.attach(account, initialPrefs: {});
  return accounts;
}

class MemoryMaterials extends MemorySecureStorageTransport {}

Future<WidgetAccounts> widgetAccounts(
  WidgetTester tester, {
  String username = 'fixture-user',
}) async {
  final accounts = WidgetAccounts();
  await accounts.activate(username, 'fixture-password');
  addTearDown(() => tester.pumpWidget(const SizedBox()));
  return accounts;
}

class WidgetAccounts extends LocalAccountStore {
  WidgetAccounts() : super(SecureStorage(transport: MemoryMaterials()));
  Future<void> settle(WidgetTester tester) => tester.pump();
}
