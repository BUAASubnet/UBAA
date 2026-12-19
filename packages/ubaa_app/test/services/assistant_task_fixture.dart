import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'assistant_agenda_fakes.dart';

class AuthSession extends FakeAssistantTurn {
  final tickets = <int>[];
  BigInt? generation;
  void need(BridgeAgentNeedKind kind, int serial) {
    replies.add(
      BridgeAgentEvent(
        turnId: BigInt.one,
        kind: BridgeAgentEventKind.need,
        need: BridgeAgentNeed(
          kind: kind,
          confirmations: const [],
          ticket: BridgeAgentTicket(
            turnId: BigInt.one,
            ticketId: BigInt.from(serial),
            authGeneration: BigInt.one,
          ),
        ),
      ),
    );
  }

  @override
  Future<bool> handoffReauth({
    required BridgeAgentTicket ticket,
    required BridgeSharedAccount scope,
    required BridgeClient client,
    BridgeAgendaStore? agenda,
    BridgeAiMemories? memories,
    required BridgeAgentAccess access,
  }) async {
    generation = access.authGeneration;
    tickets.add(ticket.ticketId.toInt());
    finish();
    return true;
  }
}
