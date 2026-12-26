import 'dart:async';

import 'package:ubaa_bindings/ubaa_bindings.dart';

class FakeAiPage implements BridgeAgentHistoryTurn {
  String? savedPrompt;
  String? savedAnswer;
  List<BridgeAiHistoryCard> savedReads = [];
  List<BridgeAgentOutcome> savedOutcomes = [];
  @override
  Future<void> finish({
    required List<BridgeAgentOutcome> outcomes,
    required List<BridgeAiHistoryCard> reads,
    required String prompt,
    required String answer,
    required int calls,
  }) async {
    savedAnswer = answer;
    savedPrompt = prompt;
    savedReads = reads;
    savedOutcomes = outcomes;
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
  final receivers = <(String, String)>[];
  final created = <String>[];
  bool revoked = false;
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
  void revoke() => revoked = true;
  @override
  Future<BridgeAgentHistoryTurn> beginAgent({
    required String account,
    required String id,
    required String service,
  }) {
    receivers.add((id, service));
    return Future.value(lastPage = FakeAiPage());
  }

  @override
  Future<List<ConversationSummary>> list() async {
    if (!reading.isCompleted) reading.complete();
    await delayRead?.future;
    return [
      ConversationSummary(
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
  final _items = <String, String>{};
  int _nextId = 0;
  @override
  Future<void> save({String? id, required String content}) async {
    _items[id ?? 'memory-${++_nextId}'] = content;
  }

  @override
  Future<void> delete({required String id}) async {
    _items.remove(id);
  }

  int clears = 0;
  @override
  Future<void> clear() async {
    clears++;
    _items.clear();
  }

  int localClears = 0;
  @override
  Future<void> clearLocalData() async {
    localClears++;
    _items.clear();
  }

  bool released = false;
  final reading = Completer<void>();
  Completer<void>? pending;
  @override
  Future<List<PersonalMemory>> list() async {
    if (!reading.isCompleted) reading.complete();
    await pending?.future;
    return [
      for (final entry in _items.entries)
        PersonalMemory(id: entry.key, content: entry.value, updatedAtMs: 1000),
    ];
  }

  @override
  void dispose() => released = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}
