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
            kind: _memoryKind(item.kind),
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
    (handle) =>
        handle.save(id: id, kind: _bridgeKind(kind), topic: topic, text: text),
  );

  @override
  Future<void> delete(String id) =>
      owner.withMemories((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => owner.withMemories((handle) => handle.clear());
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

extension on AccountAssistant {
  Future<void> _bindMemory(
    BridgeAiTurn turn,
    AiTurnTools tools,
    Future<bool> Function() valid,
    bool Function() current,
  ) async {
    final scope = tools.recall;
    await withMemories((handle) async {
      if (!current()) return;
      await turn.bindMemories(
        memories: handle,
        recall: scope == null
            ? null
            : BridgeAiRecall(kind: _bridgeKind(scope.kind), topic: scope.topic),
        decide: (input) async {
          try {
            if (!current() || !await valid()) return -1;
            final request = AiMemoryRequest(
              switch (input.action) {
                BridgeAiMemoryAction.confirm => AiMemoryAction.confirm,
                BridgeAiMemoryAction.show_ => AiMemoryAction.show,
                BridgeAiMemoryAction.choose => AiMemoryAction.choose,
              },
              kind: input.kind == null ? null : _memoryKind(input.kind!),
              topic: input.topic,
              text: input.text,
              choices: input.choices,
            );
            final result = await tools.decide!(request);
            return current() && await valid() ? result : -1;
          } on Object {
            return -1;
          }
        },
      );
    });
  }
}
