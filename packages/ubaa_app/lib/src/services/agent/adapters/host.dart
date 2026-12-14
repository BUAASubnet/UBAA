import 'package:ubaa_bindings/ubaa_bindings.dart';
import '../host_resources.dart';
import 'agenda_adapter.dart';
import 'assignments_adapter.dart';

final class AgentHost {
  AgentHost(this.assignments, this.agenda);
  final AgentAssignmentsAdapter assignments;
  final AgentAgendaAdapter agenda;

  Future<BridgeAgentReply> call(
    BridgeAgentHostCall request,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    try {
      switch (request.kind) {
        case BridgeAgentHostKind.read:
          final read = request.read!;
          return await switch (read.kind) {
            BridgeAgentReadKind.assignments => assignments.assignments(),
            BridgeAgentReadKind.assignmentDetail => assignments.detail(read),
            BridgeAgentReadKind.checkAgenda => agenda.check(read.agenda!),
          };
        case BridgeAgentHostKind.prepare:
          return await agenda.prepare(request.agenda!, resources);
        case BridgeAgentHostKind.submit:
          return await agenda.submit(request, resources, valid);
      }
    } on Exception {
      if (request.kind == BridgeAgentHostKind.submit) {
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.submitted,
          outcome: BridgeWriteOutcome(
            kind: BridgeWriteOutcomeKind.unknown,
            reason: '请只读核对日程',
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
