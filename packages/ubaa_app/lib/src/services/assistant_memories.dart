import 'dart:async';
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

final class AccountMemories implements AiMemoryService, AiMemoryEvents {
  AccountMemories(this._withMemories);
  final _events = StreamController<void>.broadcast();
  @override
  Stream<void> get changes => _events.stream;
  void notifyChanged() {
    if (!_events.isClosed) _events.add(null);
  }

  void dispose() => unawaited(_events.close());

  Future<void> _write(Future<void> Function(BridgeAiMemories) action) async {
    await _withMemories(action);
    notifyChanged();
  }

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
      _write((handle) => handle.setEnabled(enabled: enabled));

  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
    AiMemoryStudy? study,
  }) => _write(
    (handle) => handle.save(
      id: id,
      kind: _bridgeKind(kind),
      topic: topic,
      text: text,
      study: study?.toBridge(),
    ),
  );

  @override
  Future<void> delete(String id) => _write((handle) => handle.delete(id: id));

  @override
  Future<void> clear() => _write((handle) => handle.clear());

  // 仅取本机已授权的结构化标签，读取时 Rust 再核对记忆开关。
  Future<T> forStudy<T>(Future<T> Function(BridgeAiMemories) action) =>
      _withMemories(action);
  Future<AiSeatPreference?> seatPreference() => _withMemories((handle) async {
    final item = await handle.seatPreference();
    return item?.toDomain();
  });

  Future<bool> bind(
    BridgeAiTurn turn,
    AiTurnTools tools,
    Future<bool> Function() valid,
    bool Function() current,
  ) async {
    final decide = tools.decide;
    if (decide == null || !current()) return false;
    final scope = tools.recall;
    return _withMemories((handle) async {
      if (!await valid() || !current()) return false;
      return turn.bindMemories(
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
            tools.onEvent?.call(
              AiActivity.memory,
              input.action == BridgeAiMemoryAction.confirm
                  ? AiPhase.suggestion
                  : AiPhase.interaction,
            );
            final result = await decide(request);
            if (!await valid() || !current()) return -1;
            if (result < 0)
              tools.onEvent?.call(AiActivity.memory, AiPhase.declined);
            return result;
          } on Object {
            return -1;
          }
        },
      );
    });
  }
}

extension on BridgeAiSeatPreference {
  AiSeatPreference toDomain() =>
      (library: library_, floor: floor, area: area, name: name, seat: seat);
}

extension MemoryStudyData on BridgeAiMemoryStudy {
  AiMemoryStudy toDomain() => AiMemoryStudy(
    studyWindow: studyWindow,
    seating: seating?.toDomain(),
    difficulty: difficulty,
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
    studyWindow: studyWindow,
    difficulty: difficulty,
    seating: switch (seating) {
      null => null,
      final s => BridgeAiSeatPreference(
        library_: s.library,
        floor: s.floor,
        area: s.area,
        name: s.name,
        seat: s.seat,
      ),
    },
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
