import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../host_resources.dart';

typedef _PreparedMemory = ({
  BridgeMemoryChange request,
  AiMemory? previous,
  AiMemoryKind kind,
  String topic,
  String text,
});
String _version(AiMemory row) =>
    row.updatedAt.millisecondsSinceEpoch.toString();

final class AgentMemoryAdapter {
  AgentMemoryAdapter(this.service);
  final AiMemoryService service;
  Future<BridgeAgentReply> read() async {
    final snapshot = await service.read();
    if (!snapshot.enabled) {
      return const BridgeAgentReply(
        kind: BridgeAgentReplyKind.read,
        error: BridgeAgentHostError.ineligible,
      );
    }
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.read,
      memories: [
        for (final row in snapshot.items)
          BridgeAgentMemory(
            id: row.id,
            version: _version(row),
            kind: BridgeAgentMemoryKind.values.byName(row.kind.name),
            topic: row.topic,
            text: row.text,
          ),
      ],
    );
  }

  _PreparedMemory? _resolve(
    BridgeMemoryChange request,
    AiMemorySnapshot snapshot,
  ) {
    if (!snapshot.enabled) return null;
    final previous = snapshot.items
        .where((row) => row.id == request.id)
        .singleOrNull;
    if (request.action == BridgeAgentMemoryAction.save) {
      if (request.id != null) return null;
    } else if (previous == null || _version(previous) != request.version) {
      return null;
    }
    final kind = request.kind == null
        ? previous?.kind
        : AiMemoryKind.values.byName(request.kind!.name);
    final topic = request.topic?.trim() ?? previous?.topic,
        text = request.text?.trim() ?? previous?.text;
    if (kind == null ||
        topic == null ||
        topic.isEmpty ||
        text == null ||
        text.isEmpty) {
      return null;
    }
    if (previous == null &&
        snapshot.items.any(
          (row) => row.kind == kind && row.topic == topic && row.text == text,
        )) {
      return null;
    }
    return (
      request: request,
      previous: previous,
      kind: kind,
      topic: topic,
      text: text,
    );
  }

  String _label(AiMemoryKind kind, String topic, String text) {
    final label = switch (kind) {
      AiMemoryKind.preference => '偏好',
      AiMemoryKind.goal => '目标',
      AiMemoryKind.learningExperience => '学习经历',
    };
    return '$label · $topic：$text';
  }

  Future<BridgeAgentReply> prepare(
    BridgeMemoryChange request,
    AgentHostResourceStore resources,
  ) async {
    final state = _resolve(request, await service.read());
    if (state == null) {
      return const BridgeAgentReply(
        kind: BridgeAgentReplyKind.prepared,
        error: BridgeAgentHostError.staleRef,
      );
    }
    final previous = state.previous;
    final label = _label(state.kind, state.topic, state.text);
    final target =
        previous != null && request.action == BridgeAgentMemoryAction.update
        ? '${_label(previous.kind, previous.topic, previous.text)} → $label'
        : label;
    final consequence = switch (request.action) {
      BridgeAgentMemoryAction.save => '保存为长期记忆，供后续授权查询',
      BridgeAgentMemoryAction.update => '替换原有长期记忆',
      BridgeAgentMemoryAction.delete => '删除这条长期记忆，无法撤销',
    };
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      preparedMemory: BridgePreparedMemory(
        memory: request,
        hostResourceToken: resources.put(state),
        confirmation: BridgeAgentConfirmation(
          target: target,
          conflicts: const [],
          consequence: consequence,
        ),
      ),
    );
  }

  Future<BridgeAgentReply> submit(
    BridgeAgentHostCall call,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    const rejected = BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      outcome: BridgeWriteOutcome(
        kind: BridgeWriteOutcomeKind.rejected,
        reason: '记忆已变化，请重新确认',
      ),
    );
    if (call.submitToken == null || call.hostResourceToken == null) {
      return rejected;
    }
    final state = resources.take<_PreparedMemory>(call.hostResourceToken!);
    if (state == null || state.request != call.memory) return rejected;
    final before = await service.read();
    final current = _resolve(state.request, before);
    if (current == null ||
        current.previous?.text != state.previous?.text ||
        current.previous?.kind != state.previous?.kind ||
        current.previous?.topic != state.previous?.topic ||
        !await valid()) {
      return rejected;
    }
    final id = state.request.id;
    final delete = state.request.action == BridgeAgentMemoryAction.delete;
    if (delete) {
      await service.delete(id!);
    } else {
      await service.save(
        id: id,
        kind: state.kind,
        topic: state.topic,
        text: state.text,
        study:
            state.kind == state.previous?.kind &&
                state.kind != AiMemoryKind.preference
            ? state.previous?.study
            : null,
      );
    }
    final after = await service.read();
    final match = delete
        ? (after.items.any((row) => row.id == id) ? null : id)
        : after.items
              .where(
                (row) =>
                    (id == null
                        ? !before.items.any((old) => old.id == row.id)
                        : id == row.id) &&
                    row.kind == state.kind &&
                    row.topic == state.topic &&
                    row.text == state.text,
              )
              .singleOrNull
              ?.id;
    final verified = after.enabled && match != null;
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      outcome: BridgeWriteOutcome(
        kind: verified
            ? BridgeWriteOutcomeKind.verified
            : BridgeWriteOutcomeKind.unknown,
        memoryId: verified ? match : null,
      ),
    );
  }
}
