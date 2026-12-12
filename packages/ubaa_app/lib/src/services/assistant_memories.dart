part of 'assistant.dart';

Future<BridgeAiMemories> _openMemories({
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

final class _AccountMemories implements AiMemoryService {
  const _AccountMemories(this.owner);
  final AccountAssistant owner;

  @override
  Future<AiMemorySnapshot> read() => owner.withMemories((handle) async {
    final result = await handle.snapshot();
    return (
      enabled: result.enabled,
      items: [
        for (final item in result.items)
          AiMemory(
            id: item.id,
            kind: switch (item.kind) {
              BridgeAiMemoryKind.preference => AiMemoryKind.preference,
              BridgeAiMemoryKind.goal => AiMemoryKind.goal,
              BridgeAiMemoryKind.learningExperience =>
                AiMemoryKind.learningExperience,
            },
            topic: item.topic,
            text: item.text,
            inferred: item.inferred,
            updatedAt: DateTime.fromMillisecondsSinceEpoch(
              item.updatedAtMs.toInt(),
            ),
          ),
      ],
    );
  });

  @override
  Future<void> setEnabled(bool enabled) =>
      owner.withMemories((handle) => handle.setEnabled(enabled: enabled));

  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
  }) => owner.withMemories(
    (handle) => handle.save(
      id: id,
      kind: switch (kind) {
        AiMemoryKind.preference => BridgeAiMemoryKind.preference,
        AiMemoryKind.goal => BridgeAiMemoryKind.goal,
        AiMemoryKind.learningExperience =>
          BridgeAiMemoryKind.learningExperience,
      },
      topic: topic,
      text: text,
    ),
  );

  @override
  Future<void> delete(String id) =>
      owner.withMemories((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => owner.withMemories((handle) => handle.clear());
}
