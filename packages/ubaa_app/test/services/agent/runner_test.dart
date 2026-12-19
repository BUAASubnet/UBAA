import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/agent/runner.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

class _Session implements BridgeAgentSession {
  final replies = <BridgeAgentReply>[];
  BigInt? cancelled;
  @override
  Future<BridgeDataScope?> cancelTurn({required BigInt turnId}) async {
    cancelled = turnId;
    return null;
  }

  @override
  Future<bool> replyInteraction({
    required BridgeAgentTicket ticket,
    required BridgeAgentReply reply,
  }) async {
    replies.add(reply);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('表单期间接收方变更不回传结果', () async {
    final session = _Session();
    var current = true;
    final runner = AgentTurnRunner(
      session,
      valid: () async => current,
      onEvent: (_) {},
      interact: (_) async {
        current = false;
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.interactiveInput,
        );
      },
    );
    final id = BigInt.one;
    await runner.run(
      () => Stream.value(
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: id,
              ticketId: id,
              authGeneration: id,
            ),
            kind: BridgeAgentNeedKind.interactiveInput,
            confirmations: const [],
          ),
        ),
      ),
    );
    expect(session.cancelled, id);
    expect(session.replies, isEmpty);
  });
  test('进度、正文、重置和结束只核对轮次，确认回传原票据', () async {
    var checks = 0, events = 0;
    final session = _Session();
    final runner = AgentTurnRunner(
      session,
      valid: () async {
        checks++;
        return true;
      },
      onEvent: (_) => events++,
      interact: (need) async => const BridgeAgentReply(
        kind: BridgeAgentReplyKind.confirm,
        approved: true,
      ),
    );
    final id = BigInt.one;
    await runner.run(
      () => Stream.fromIterable([
        for (var index = 0; index < 100; index++) ...[
          BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.progress),
          BridgeAgentEvent(
            turnId: id,
            kind: BridgeAgentEventKind.textDelta,
            text: '字',
          ),
        ],
        BridgeAgentEvent(
          turnId: BigInt.two,
          kind: BridgeAgentEventKind.textDelta,
        ),
        BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.textReset),
        BridgeAgentEvent(
          turnId: id,
          kind: BridgeAgentEventKind.need,
          need: BridgeAgentNeed(
            ticket: BridgeAgentTicket(
              turnId: id,
              ticketId: id,
              authGeneration: id,
            ),
            kind: BridgeAgentNeedKind.confirm,
            confirmations: const [],
          ),
        ),
        BridgeAgentEvent(turnId: id, kind: BridgeAgentEventKind.finished),
      ]),
    );
    expect(checks, 3);
    expect(events, 202);
    expect(session.replies.single.approved, isTrue);
  });
}
