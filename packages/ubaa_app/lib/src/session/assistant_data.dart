import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../services/assistant_memories.dart';

/// 与已开启时使用同一个本机清理事务。保留云盘快照、同步密钥和总开关。
Future<void> clearStoredAssistantData(
  AiProfileStore profiles, {
  required String configDir,
  required bool Function() current,
  Future<BridgeAiHistory> Function({
        required String configDir,
        required String accountId,
      })
      openHistory =
      BridgeAiHistory.open,
  Future<BridgeAiMemories> Function({
        required SharedAccountBinding binding,
        required BridgeAiHistory history,
        required Uint8List accountKey,
      })
      openMemories =
      openAccountMemories,
}) async {
  void check() {
    if (!current()) throw const LocalAccountConflict();
  }

  await profiles.validateOwner();
  check();
  final history = await openHistory(
    configDir: configDir,
    accountId: profiles.accountId,
  );
  try {
    await profiles.withMemoryKey((binding, key) async {
      check();
      final memories = await openMemories(
        binding: binding,
        history: history,
        accountKey: key,
      );
      try {
        await binding.validate();
        check();
        await memories.clearLocalData();
      } finally {
        memories.dispose();
      }
    });
    check();
    await profiles.clear();
  } finally {
    history.dispose();
  }
}
