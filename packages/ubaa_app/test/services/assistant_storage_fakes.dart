import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

class FakeAccount implements BridgeSharedAccount {
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

class FakeAiPage implements BridgeAgentHistoryTurn {
  int marks = 0;
  bool? savedOnce;
  @override
  Future<void> markOnce() async {
    marks++;
  }

  @override
  Future<void> finish({
    required List<BridgeAgentWriteState> outcomes,
    required String prompt,
    required String answer,
    required BigInt calls,
    required bool once,
  }) async {
    savedOnce = once;
  }

  bool released = false;
  @override
  void dispose() => released = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

class FakeAiHistory implements BridgeAiHistory {
  late FakeAiPage lastPage;
  late BridgeAiPreview preview;
  @override
  Future<BridgeAiPreview> messages({required String id}) async => preview;

  final searches = <String>[];
  @override
  Future<List<String>> searchMessages({required String query}) async {
    searches.add(query);
    reading.complete();
    await delayRead?.future;
    return ['local-id'];
  }

  int clears = 0;
  final authorized = <(String, String)>[];
  final receivers = <(String, String)>[];
  final created = <String>[];
  bool released = false;
  bool opened = false;
  final reading = Completer<void>();
  final opening = Completer<void>();
  Completer<void>? delayRead, delayOpen;
  @override
  Future<String> create({
    required String service,
    required String title,
  }) async {
    created.add(service);
    return '对话';
  }

  @override
  Future<void> clear() async => clears++;
  @override
  Future<void> authorize({
    required String id,
    required String service,
    required int revision,
  }) async {
    expect(revision, 42);
    authorized.add((id, service));
  }

  @override
  Future<BridgeAgentHistoryTurn> beginAgent({
    required BridgeSharedAccount scope,
    required String account,
    required String id,
    required String service,
  }) {
    receivers.add((id, service));
    return Future.value(lastPage = FakeAiPage());
  }

  @override
  Future<List<BridgeAiSummary>> list() async {
    if (!reading.isCompleted) reading.complete();
    await delayRead?.future;
    return [
      BridgeAiSummary(
        id: '对话',
        title: '示例标题',
        updatedAtMs: 1000,
        service: created.first,
      ),
    ];
  }

  @override
  void dispose() => released = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

class FakeAiMemories implements BridgeAiMemories {
  BridgeAiMemoryStudy? study;
  @override
  Future<void> save({
    String? id,
    required BridgeAiMemoryKind kind,
    required String topic,
    required String text,
    BridgeAiMemoryStudy? study,
  }) async {
    this.study = study;
  }

  bool enabled = true;
  int clears = 0;
  @override
  Future<void> setEnabled({required bool enabled}) async =>
      this.enabled = enabled;
  @override
  Future<void> clear() async => clears++;

  int localClears = 0;
  @override
  Future<void> clearLocalData() async {
    localClears++;
    enabled = false;
  }

  bool released = false;
  final reading = Completer<void>();
  Completer<void>? pending;
  @override
  Future<BridgeAiMemorySnapshot> snapshot() async {
    reading.complete();
    await pending?.future;
    return BridgeAiMemorySnapshot(
      enabled: false,
      items: [
        BridgeAiMemory(
          id: 'one',
          kind: study == null
              ? BridgeAiMemoryKind.preference
              : BridgeAiMemoryKind.goal,
          study: study,
          topic: '回答',
          text: '尽量简短',
          inferred: false,
          updatedAtMs: 1000,
        ),
      ],
    );
  }

  @override
  void dispose() => released = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}
