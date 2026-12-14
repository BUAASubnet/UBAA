import 'package:ubaa_bindings/ubaa_bindings.dart';
import '../host_resources.dart';
import 'agenda_adapter.dart';
import 'memory_adapter.dart';
import 'schedule_adapter.dart';
import 'assignments_adapter.dart';

final class AgentHost {
  AgentHost(this.assignments, this.agenda, {this.memory})
    : schedule = AgentScheduleAdapter(assignments, agenda);
  final AgentScheduleAdapter schedule;
  final AgentMemoryAdapter? memory;
  final AgentAssignmentsAdapter assignments;
  final AgentAgendaAdapter agenda;

  AgentMemoryAdapter get _memory =>
      memory ?? (throw const FormatException('当前账号未提供记忆服务'));
  Future<BridgeAgentReply> call(
    BridgeAgentHostCall request,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    try {
      switch (request.kind) {
        case BridgeAgentHostKind.read:
          final read = request.read!;
          if (read.kind == BridgeAgentReadKind.memories) {
            return await _memory.read();
          }
          return await schedule.read(read);
        case BridgeAgentHostKind.prepare:
          if (request.memory case final change?) {
            return await _memory.prepare(change, resources);
          }
          if (request.agendaBatch case final items?) {
            return await agenda.prepareBatch(items, resources);
          }
          return await agenda.prepare(request.agenda!, resources);
        case BridgeAgentHostKind.submit:
          if (request.memory != null) {
            return await _memory.submit(request, resources, valid);
          }
          return await agenda.submit(request, resources, valid);
      }
    } on Exception {
      if (request.kind == BridgeAgentHostKind.submit) {
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.submitted,
          outcome: BridgeWriteOutcome(
            kind: BridgeWriteOutcomeKind.unknown,
            reason: '请只读核对操作结果',
          ),
        );
      }
      return BridgeAgentReply(
        kind: request.kind == BridgeAgentHostKind.read
            ? BridgeAgentReplyKind.read
            : BridgeAgentReplyKind.prepared,
        error: BridgeAgentHostError.unavailable,
      );
    }
  }
}
