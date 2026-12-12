import 'dart:typed_data';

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

final class AccountMemories implements AiMemoryService {
  const AccountMemories(this._withMemories);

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
            inferred: item.inferred,
            study: item.study?.toDomain(),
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
    AiMemoryStudy? study,
  }) => _withMemories(
    (handle) => handle.save(
      id: id,
      kind: _bridgeKind(kind),
      topic: topic,
      text: text,
      study: study?.toBridge(),
    ),
  );

  @override
  Future<void> delete(String id) =>
      _withMemories((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => _withMemories((handle) => handle.clear());

  Future<void> bind(
    BridgeAiTurn turn,
    AiTurnTools tools,
    Future<bool> Function() valid,
    bool Function() current,
  ) async {
    final decide = tools.decide;
    if (decide == null || !current()) return;
    final scope = tools.recall;
    await _withMemories((handle) async {
      if (!await valid() || !current()) return;
      await turn.bindMemories(
        memories: handle,
        recall: scope == null
            ? null
            : BridgeAiRecall(kind: _bridgeKind(scope.kind), topic: scope.topic),
        decide: (input) async {
          try {
            if (!await valid() || !current()) return -1;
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
            final result = await decide(request);
            return await valid() && current() ? result : -1;
          } on Object {
            return -1;
          }
        },
      );
    });
  }
}

extension on BridgeAiMemoryStudy {
  AiMemoryStudy toDomain() => AiMemoryStudy(
    dueDate: dueDate,
    progress: progress,
    followUp: followUp,
    status: switch (status) {
      BridgeAiGoalStatus.active => AiGoalStatus.active,
      BridgeAiGoalStatus.paused => AiGoalStatus.paused,
      BridgeAiGoalStatus.completed => AiGoalStatus.completed,
      null => null,
    },
    course: course,
    term: term,
    favorite: favorite,
  );
}

extension on AiMemoryStudy {
  BridgeAiMemoryStudy toBridge() => BridgeAiMemoryStudy(
    dueDate: dueDate,
    progress: progress,
    followUp: followUp,
    status: switch (status) {
      AiGoalStatus.active => BridgeAiGoalStatus.active,
      AiGoalStatus.paused => BridgeAiGoalStatus.paused,
      AiGoalStatus.completed => BridgeAiGoalStatus.completed,
      null => null,
    },
    course: course,
    term: term,
    favorite: favorite,
  );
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
