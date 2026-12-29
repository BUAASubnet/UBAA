import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/shared_accounts.dart';

import '../services/assistant_memories.dart';

/// 与已开启时使用同一个本机清理事务。保留助手总开关。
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
  Future<BridgeAiMemories> Function({required BridgeAiHistory history})
      openMemories =
      openAccountMemories,
}) async {
  void check() {
    if (!current()) throw const LocalAccountConflict();
  }

  final binding = await profiles.bindOwner();
  check();
  final history = await openAccountHistory(
    binding: binding,
    configDir: configDir,
    openHistory: openHistory,
  );
  try {
    await binding.validate();
    check();
    final memories = await openMemories(history: history);
    try {
      await binding.validate();
      check();
      await memories.clearLocalData();
    } finally {
      memories.dispose();
    }
    check();
    await profiles.clear();
  } finally {
    history.revoke();
    history.dispose();
  }
}
