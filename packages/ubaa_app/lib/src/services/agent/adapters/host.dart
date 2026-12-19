import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/live_bridge_adapter.dart';
import '../../../session/app_session_writes.dart';
import '../host_resources.dart';
import 'agenda_adapter.dart';
import 'domain_host.dart';
import 'memory_adapter.dart';
import 'read_error.dart';
import 'schedule_adapter.dart';
import 'assignments_adapter.dart';
import 'loans_adapter.dart';
import 'spaces_adapter.dart';

final class AgentHost {
  AgentHost(
    this.assignments,
    this.agenda, {
    this.memory,
    this.loans,
    this.spaces,
    this.domains,
  }) : schedule = AgentScheduleAdapter(assignments, agenda);
  factory AgentHost.live(
    AgentAssignmentsAdapter assignments,
    AgentAgendaAdapter agenda,
    LiveBridgeSessionClient client,
    AppSessionWrites writes,
    AiBusinessInteraction interaction, {
    AgentMemoryAdapter? memory,
    AssistantHostActions? hostActions,
  }) => AgentHost(
    assignments,
    agenda,
    memory: memory,
    loans: AgentLoansAdapter.live(assignments.store, client, writes),
    spaces: AgentSpacesAdapter(assignments.store, writes, interaction),
    domains: AgentDomainHost(
      assignments.store,
      client,
      writes,
      interaction,
      hostActions,
      () => client.accountId,
      agenda.route,
    ),
  );
  final AgentDomainHost? domains;
  final AgentScheduleAdapter schedule;
  final AgentMemoryAdapter? memory;
  final AgentLoansAdapter? loans;
  final AgentSpacesAdapter? spaces;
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
      if (request.academic != null ||
          request.campusInfo != null ||
          request.files != null ||
          request.app != null ||
          request.exercise != null) {
        final adapter = domains ?? (throw const FormatException('当前账号未提供业务服务'));
        return await adapter.call(request, resources, valid);
      }
      if (request.campusRequest case final campus?) {
        switch (campus.kind) {
          case BridgeCampusOperation.loans ||
              BridgeCampusOperation.checkLoan ||
              BridgeCampusOperation.renew:
            final adapter =
                loans ?? (throw const FormatException('当前账号未提供借阅服务'));
            return await adapter.call(request, resources, valid);
          case BridgeCampusOperation.spaces ||
              BridgeCampusOperation.refreshSpace ||
              BridgeCampusOperation.bookingDetail ||
              BridgeCampusOperation.checkSpace ||
              BridgeCampusOperation.reserve ||
              BridgeCampusOperation.cancel:
            final adapter =
                spaces ?? (throw const FormatException('当前账号未提供预约服务'));
            return await adapter.call(request, resources, valid);
        }
      }
      switch (request.kind) {
        case BridgeAgentHostKind.read:
          final read = request.read!;
          if (read.kind == BridgeAgentReadKind.memories) {
            return await _memory.read();
          }
          return await schedule.read(read, valid);
        case BridgeAgentHostKind.prepare:
          if (request.memory case final change?) {
            return await _memory.prepare(change, resources);
          }
          if (request.agendaBatch case final items?) {
            return await agenda.prepareBatch(items, resources, valid);
          }
          return await agenda.prepare(request.agenda!, resources, valid);
        case BridgeAgentHostKind.submit:
          if (request.memory != null) {
            return await _memory.submit(request, resources, valid);
          }
          return await agenda.submit(request, resources, valid);
      }
    } on UiError catch (error) {
      return _failure(request.kind, error);
    } on Exception catch (error) {
      return _failure(request.kind, error);
    }
  }

  BridgeAgentReply _failure(BridgeAgentHostKind kind, Object error) {
    if (kind == BridgeAgentHostKind.submit) {
      return const BridgeAgentReply(
        kind: BridgeAgentReplyKind.submitted,
        outcome: BridgeWriteOutcome(
          kind: BridgeWriteOutcomeKind.unknown,
          reason: '请只读核对操作结果',
        ),
      );
    }
    return BridgeAgentReply(
      kind: kind == BridgeAgentHostKind.read
          ? BridgeAgentReplyKind.read
          : BridgeAgentReplyKind.prepared,
      error: requiresAgentAuth(error)
          ? BridgeAgentHostError.authRequired
          : BridgeAgentHostError.unavailable,
    );
  }
}
