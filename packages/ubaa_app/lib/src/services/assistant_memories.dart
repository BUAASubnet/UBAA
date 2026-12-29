import 'package:flutter/foundation.dart';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';

Future<BridgeAiHistory> openAccountHistory({
  required SharedAccountBinding binding,
  required String configDir,
  required Future<BridgeAiHistory> Function({
    required String configDir,
    required String accountId,
  })
  openHistory,
}) {
  final directory = binding.directory;
  if (directory == null) {
    return openHistory(configDir: configDir, accountId: binding.account.id);
  }
  return BridgeAiHistory.openDesktop(
    configDir: configDir,
    accountId: binding.account.id,
    directory: directory,
    generation: binding.generation,
  );
}

Future<BridgeAiMemories> openAccountMemories({
  required BridgeAiHistory history,
}) => BridgeAiMemories.open(history: history);

final class AccountMemories extends ChangeNotifier implements AiMemoryService {
  void notifyChanged() => notifyListeners();
  AccountMemories(this._withMemories);
  final Future<T> Function<T>(Future<T> Function(BridgeAiMemories) action)
  _withMemories;

  @override
  Future<List<AiMemory>> read() => _withMemories(
    (handle) async => [
      for (final item in await handle.list())
        AiMemory(
          id: item.id,
          content: item.content,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            item.updatedAtMs.toInt(),
          ),
        ),
    ],
  );

  @override
  Future<void> save({String? id, required String content}) =>
      _withMemories((handle) => handle.save(id: id, content: content));

  @override
  Future<void> delete(String id) =>
      _withMemories((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => _withMemories((handle) => handle.clear());
}
