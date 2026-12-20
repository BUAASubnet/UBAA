import 'dart:async';

import 'package:ubaa_domain/ubaa_domain.dart';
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

  BridgeRecordingRequest? recording;
  final response = Completer<BridgeRecordingReply>();
  @override
  Future<BridgeRecordingReply> askRecording({
    required BridgeRecordingRequest request,
  }) {
    recording = request;
    started.complete();
    return response.future;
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
  Stream<BridgeAgentEvent> startTurn({
    required BridgeAgentTurnInput input,
    required BridgeAgentLimits limits,
  }) {
    prompts.add(input.text ?? input.notice ?? input.draftRef!);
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
  Future<BridgeDataScope?> cancelTurn({required BigInt turnId}) async {
    cancel();
    return null;
  }

  void finish([String? text]) {
    if (text != null)
      replies.add(
        BridgeAgentEvent(
          turnId: BigInt.one,
          kind: BridgeAgentEventKind.textDelta,
          text: text,
        ),
      );
    replies.add(
      BridgeAgentEvent(
        turnId: BigInt.one,
        kind: BridgeAgentEventKind.finished,
        usage: BridgeAgentUsage(
          rounds: BigInt.one,
          tools: BigInt.zero,
          requests: BigInt.one,
        ),
      ),
    );
  }

  @override
  void cancel() {
    cancelled = true;
    unawaited(replies.close());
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
