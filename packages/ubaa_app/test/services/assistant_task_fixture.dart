import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'assistant_agenda_fakes.dart';

class AuthSession extends FakeAssistantTurn {
  final tickets = <int>[];
  int? generation;
  void need(BridgeAgentNeedKind kind, int serial) {
    replies.add(
      BridgeAgentEvent(
        turnId: 1,
        kind: BridgeAgentEventKind.need,
        need: BridgeAgentNeed(
          kind: kind,
          confirmations: const [],
          ticket: BridgeAgentTicket(
            turnId: 1,
            ticketId: serial,
            authGeneration: 1,
          ),
        ),
      ),
    );
  }

  @override
  Future<bool> handoffReauth({
    required BridgeAgentTicket ticket,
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
