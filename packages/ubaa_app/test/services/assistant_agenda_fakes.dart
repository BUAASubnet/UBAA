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

  final prompts = <String>[];
  final started = Completer<void>();
  final replies = StreamController<BridgeAgentEvent>();
  bool cancelled = false, released = false;
  @override
  Stream<BridgeAgentEvent> startTurn({
    required String prompt,
    required BridgeAgentLimits limits,
  }) {
    prompts.add(prompt);
    started.complete();
    return replies.stream;
  }

  @override
  Future<void> supersedeTurn() async => cancel();
  @override
  Future<void> cancelTurn({required BigInt turnId}) async => cancel();
  @override
  Future<void> grantPermission({
    required BridgeAgentCategory category,
    required BridgeAgentDecision decision,
  }) async {}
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
          usedEphemeralOnce: false,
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
