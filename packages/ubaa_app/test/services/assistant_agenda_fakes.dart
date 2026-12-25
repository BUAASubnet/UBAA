import 'dart:async';

import 'package:ubaa_app/domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

class FakeAssistantTurn implements BridgeAiTurn, BridgeAgentSession {
  final capability = Completer<BridgeAiCapabilities>();
  int probes = 0;
  @override
  Future<BridgeAiCapabilities> probe() {
    probes++;
    started.complete();
    return capability.future;
  }

  @override
  Future<BridgeAiCapabilities> probeAuto({required bool explicitProtocol}) {
    probes++;
    started.complete();
    return capability.future;
  }

  final interaction = Completer<BridgeAgentReply>();
  @override
  Future<bool> replyInteraction({
    required BridgeAgentTicket ticket,
    required BridgeAgentReply reply,
  }) async {
    interaction.complete(reply);
    return true;
  }

  final prompts = <String>[];
  BridgeAgentTurnInput? lastInput;
  final started = Completer<void>();
  final replies = StreamController<BridgeAgentEvent>();
  bool cancelled = false, released = false;
  @override
  Stream<BridgeAgentEvent> startTurn({required BridgeAgentTurnInput input}) {
    prompts.add(input.text ?? '');
    lastInput = input;
    started.complete();
    return replies.stream;
  }

  @override
  Future<BridgeDataScope?> supersedeTurn() async {
    cancel();
    return null;
  }

  @override
  Future<BridgeDataScope?> cancelTurn({required int turnId}) async {
    cancel();
    return null;
  }

  void finish([String? text]) {
    if (text != null)
      replies.add(
        BridgeAgentEvent(
          turnId: 1,
          kind: BridgeAgentEventKind.textDelta,
          text: text,
        ),
      );
    replies.add(
      BridgeAgentEvent(
        turnId: 1,
        kind: BridgeAgentEventKind.finished,
        usage: BridgeAgentUsage(rounds: 1, tools: 0, requests: 1),
      ),
    );
  }

  @override
  void cancel() {
    cancelled = true;
    unawaited(replies.close());
  }

  bool closed = false;
  @override
  Future<void> close() async {
    closed = true;
  }

  @override
  void dispose() {
    released = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

AiTurnTools testChatTools([void Function(AiTaskEvent)? receive]) =>
    AiTurnTools(onCard: (_) {}, onTask: receive ?? (_) {});
