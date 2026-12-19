import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../session/account_lifecycle.dart' show captureNativeAccount;

Future<BridgeAiMemories> openAccountMemories({
  required SharedAccountBinding binding,
  required BridgeAiHistory history,
  required Uint8List accountKey,
}) async {
  final scope = await captureNativeAccount(binding);
  try {
    return await BridgeAiMemories.open(
      history: history,
      scope: scope,
      accountKey: accountKey,
    );
  } finally {
    scope.dispose();
  }
}

final class AccountMemories extends ChangeNotifier implements AiMemoryService {
  void notifyChanged() => notifyListeners();
  AccountMemories(this._withMemories);
  // 每次借用句柄都由账号服务核对代次、取钥和释放，不能缓存已打开的记忆。
  final Future<T> Function<T>(Future<T> Function(BridgeAiMemories) action)
  _withMemories;

  @override
  Future<AiMemorySnapshot> read() => _withMemories((handle) async {
    final result = await handle.snapshot();
    return (
      enabled: result.enabled,
      items: [
        for (final item in result.items)
          AiMemory(
            id: item.id,
            kind: _memoryKind(item.kind),
            topic: item.topic,
            text: item.text,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              item.updatedAtMs.toInt(),
            ),
          ),
      ],
    );
  });

  @override
  Future<void> setEnabled(bool enabled) =>
      _withMemories((handle) => handle.setEnabled(enabled: enabled));

  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
  }) => _withMemories(
    (handle) =>
        handle.save(id: id, kind: _bridgeKind(kind), topic: topic, text: text),
  );

  @override
  Future<void> delete(String id) =>
      _withMemories((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => _withMemories((handle) => handle.clear());
}

AiMemoryKind _memoryKind(BridgeAiMemoryKind kind) => switch (kind) {
  BridgeAiMemoryKind.preference => AiMemoryKind.preference,
  BridgeAiMemoryKind.goal => AiMemoryKind.goal,
  BridgeAiMemoryKind.learningExperience => AiMemoryKind.learningExperience,
};
BridgeAiMemoryKind _bridgeKind(AiMemoryKind kind) => switch (kind) {
  AiMemoryKind.preference => BridgeAiMemoryKind.preference,
  AiMemoryKind.goal => BridgeAiMemoryKind.goal,
  AiMemoryKind.learningExperience => BridgeAiMemoryKind.learningExperience,
};
