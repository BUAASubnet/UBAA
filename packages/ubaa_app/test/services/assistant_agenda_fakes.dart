import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'assistant_storage_fakes.dart';

class FakeAssistantTurn implements BridgeAiTurn {
  @override
  Future<BridgeTaskRoute> routeTask({
    required String prompt,
    required BridgeTaskEntry entry,
  }) async => BridgeTaskRoute.legacy;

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

  bool? selected;
  FutureOr<BridgeRecordState> Function(BridgeRecordQuery?)? read;
  @override
  Future<void> bindRecord({
    required bool selected,
    required FutureOr<BridgeRecordState> Function(BridgeRecordQuery?) read,
  }) async {
    this.selected = selected;
    this.read = read;
  }

  BridgeAiRecall? recall;
  FutureOr<int> Function(BridgeAiMemoryRequest)? decide;
  @override
  Future<bool> bindMemories({
    required BridgeAiMemories memories,
    BridgeAiRecall? recall,
    required FutureOr<int> Function(BridgeAiMemoryRequest) decide,
  }) async {
    this.recall = recall;
    this.decide = decide;
    return true;
  }

  final prompts = <String>[];
  @override
  Future<BridgeAiAgendaReceipt?> prepareActions({
    required BridgeAiConversation conversation,
    required BridgeAiAgendaInput input,
    required FutureOr<BridgeAiAgendaReply> Function(BridgeAiAgendaRequest) host,
  }) async {
    expect(input.requestCampus, isTrue);
    return null;
  }

  @override
  Future<BridgeAiNext> finishActions({
    required BridgeAiConversation conversation,
  }) async {
    expect(conversation, same(page));
    return BridgeAiNext(
      requestCampus: prompts.length == 1,
      chooseCampus: false,
    );
  }

  final started = Completer<void>();
  final replies = StreamController<BridgeAiChunk>();
  late FakeAiPage page;
  bool cancelled = false;
  bool released = false;
  @override
  Stream<BridgeAiChunk> chat({
    required String prompt,
    required BridgeAiConversation conversation,
  }) {
    prompts.add(prompt);
    if (started.isCompleted) {
      expect(conversation, same(page));
      return Stream.value(const BridgeAiChunk(text: '已查询'));
    }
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
