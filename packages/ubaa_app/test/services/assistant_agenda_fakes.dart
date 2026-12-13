import 'dart:async';

import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'assistant_storage_fakes.dart';

class FakeAssistantTurn implements BridgeAiTurn {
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
  final replies = StreamController<BridgeTaskEvent>();
  late FakeAiPage page;
  bool cancelled = false;
  bool released = false;
  late BridgeTaskAccess access;
  @override
  Stream<BridgeTaskEvent> startTask({
    BridgeTaskEntry? entry,
    required String prompt,
    required bool readOnly,
    required BridgeTaskAccess access,
    required BridgeAiConversation conversation,
  }) {
    this.access = access;
    prompts.add(prompt);
    page = conversation as FakeAiPage;
    started.complete();
    return replies.stream;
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
BridgeTaskEvent textReply([String? text]) => BridgeTaskEvent(
  kind: BridgeTaskEventKind.finished,
  phase: BridgeTaskPhase.finished,
  finished: BridgeTaskFinished(stop: BridgeTaskStop.finished, message: text),
);
