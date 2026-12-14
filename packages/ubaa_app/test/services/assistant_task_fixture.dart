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
          category: kind == BridgeAgentNeedKind.permission
              ? const BridgeAgentCategory(
                  kind: BridgeAgentCategoryKind.daily,
                  name: 'library_loans',
                )
              : null,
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
  Future<bool> replyInteraction({
    required BridgeAgentTicket ticket,
    required BridgeAgentReply reply,
  }) async {
    tickets.add(ticket.ticketId.toInt());
    if (reply.decision != BridgeAgentDecision.allowAlways) return false;
    need(BridgeAgentNeedKind.reauth, 2);
    return true;
  }

  @override
  Future<bool> handoffReauth({
    required BridgeAgentTicket ticket,
    required BridgeSharedAccount scope,
    required String accountId,
    required BigInt authGeneration,
  }) async {
    generation = authGeneration;
    tickets.add(ticket.ticketId.toInt());
    finish();
    return true;
  }
}
