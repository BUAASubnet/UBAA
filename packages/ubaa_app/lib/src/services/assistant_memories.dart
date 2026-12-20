import 'package:flutter/foundation.dart';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../session/account_lifecycle.dart' show captureNativeAccount;

Future<BridgeAiMemories> openAccountMemories({
  required SharedAccountBinding binding,
  required BridgeAiHistory history,
}) async {
  final scope = await captureNativeAccount(binding);
  try {
    return await BridgeAiMemories.open(history: history, scope: scope);
  } finally {
    scope.dispose();
  }
}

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
