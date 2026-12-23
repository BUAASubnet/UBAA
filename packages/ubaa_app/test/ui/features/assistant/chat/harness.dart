import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';

const primaryProfile = AiModelProfile(
  consentConfirmed: true,
  id: 'a',
  name: '常用服务',
  baseUrl: 'https://one.example.org',
  model: 'model-a',
);
const secondaryProfile = AiModelProfile(
  consentConfirmed: true,
  id: 'b',
  name: '备用服务',
  baseUrl: 'https://two.example.org',
  model: 'model-b',
);

class _FakeChatMemories implements AiMemoryService {
  final items = <AiMemory>[];

  @override
  Future<List<AiMemory>> read() async => List.of(items);

  @override
  Future<void> save({String? id, required String content}) async {
    items.removeWhere((item) => item.id == id);
    items.add(
      AiMemory(
        id: id ?? 'mem-${items.length}',
        content: content,
        updatedAt: DateTime(2026),
      ),
    );
  }

  @override
  Future<void> delete(String id) async =>
      items.removeWhere((item) => item.id == id);

  @override
  Future<void> clear() async => items.clear();
}

class ChatTestService implements AiService {
  final _defaultMemories = _FakeChatMemories();

  @override
  AiMemoryService get memories => memory ?? _defaultMemories;
  AiMemoryService? memory;
  List<AiModelProfile> items = [primaryProfile, secondaryProfile];
  AiTurnTools? lastTools;
  final prompts = <String>[];
  List<AiImageAttachment> lastImages = const [];
  List<BhpanLocalFile> lastFiles = const [];
  final streams = <StreamController<String>>[];
  StreamController<String> get output => streams.last;
  Object? readError, sendError;
  int reads = 0;
  final created = <String>[];
  final ids = <String?>[];
  final recipients = <String>[];
  int revision = 17;
  final history = <AiConversation>[];
  final records = <String, List<AiMessage>>{};
  final deleted = <String>[];
  int clears = 0, resets = 0;
  Object? historyError, createError, messagesError;
  Completer<String>? creating;
  Completer<void>? deleting;
  Completer<List<AiMessage>>? restoring;

  @override
  Future<List<AiConversation>> conversations() async {
    if (historyError case final error?) throw error;
    return List.of(history);
  }

  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    created.add(title);
    if (createError case final error?) throw error;
    if (creating case final pending?) return pending.future;
    final id = 'saved-${created.length}';
    expect(serviceId, items.first.id);
    return id;
  }

  int messageReads = 0;
  final searchTerms = <String>[];
  Completer<List<String>>? searching;
  @override
  Future<List<String>> searchMessages(String query) async {
    searchTerms.add(query);
    if (searching case final pending?) return pending.future;
    return [
      for (final e in records.entries)
        if (e.value.any((m) => m.text.toLowerCase().contains(query))) e.key,
    ];
  }

  @override
  Future<AiPreview> messages(String id) async {
    messageReads++;
    if (messagesError case final error?) throw error;
    return (
      revision: revision,
      messages: restoring == null
          ? records[id] ?? <AiMessage>[]
          : await restoring!.future,
    );
  }

  @override
  Future<void> renameConversation(String id, String title) async {
    history[history.indexWhere((item) => item.id == id)] = chatItem(id, title);
  }

  @override
  Future<void> deleteConversation(String id) async {
    deleted.add(id);
    await deleting?.future;
    history.removeWhere((item) => item.id == id);
  }

  @override
  Future<void> clearConversations() async {
    clears++;
    history.clear();
  }

  @override
  Future<void> clearLocalData() async {
    await clearConversations();
    items = [];
  }

  @override
  Future<List<AiModelProfile>> profiles() async {
    reads++;
    if (readError case final error?) throw error;
    return items;
  }

  @override
  Future<void> select(String id) async {
    items = [
      items.singleWhere((item) => item.id == id),
      ...items.where((item) => item.id != id),
    ];
  }

  @override
  Stream<String> chat(
    String prompt, {
    List<AiImageAttachment> images = const [],
    List<BhpanLocalFile> files = const [],
    bool webSearch = true,
    required AiModelProfile expectedProfile,
    required String conversationId,
    required AiTurnTools tools,
  }) {
    expect(expectedProfile, items.first);
    recipients.add(expectedProfile.id);
    ids.add(conversationId);
    lastTools = tools;
    prompts.add(prompt);
    lastImages = images;
    lastFiles = files;
    if (sendError case final error?) throw error;
    streams.add(StreamController<String>());
    return output.stream;
  }

  @override
  Future<void> delete(String id) => throw UnimplementedError();
  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    expect(apiKey, isNull);
    items = [for (final item in items) item.id == profile.id ? profile : item];
  }

  @override
  Future<List<String>> listModels(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => throw UnimplementedError();
  @override
  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) => throw UnimplementedError();
}

AiConversation chatItem(String id, String title) => AiConversation(
  id: id,
  serviceId: primaryProfile.id,
  title: title,
  updatedAt: DateTime(2026, 12, 12, 9, 30),
);

Future<void> pressChatButton(WidgetTester tester, String tooltip) async {
  if (const {
    '单笔办理',
    '退出单笔办理',
    '校园查询',
    '本轮参考记忆',
    '从通知导入',
    '模型服务',
    '工具能力',
    '展开全屏',
    '切换半屏',
    '个人记忆',
  }.contains(tooltip)) {
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(tooltip).last);
    await tapChatText(tester, tooltip);
    return;
  }
  await tester.tap(find.byTooltip(tooltip).first);
  await tester.pumpAndSettle();
}

Future<void> tapChatText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

Future<void> replyToChat(
  WidgetTester tester,
  ChatTestService service,
  String answer,
) async {
  final id = service.ids.last;
  if (id != null) {
    if (!service.history.any((item) => item.id == id)) {
      service.history.insert(0, chatItem(id, service.created.last));
    }
    service.records[id] = [
      ...?service.records[id],
      AiMessage(text: service.prompts.last, fromUser: true),
      AiMessage(text: answer, fromUser: false),
    ];
  }
  service.output.add(answer);
  await service.output.close();
  await tester.pumpAndSettle();
}

Finder get chatInput => find.descendant(
  of: find.byType(AiChatPage),
  matching: find.byType(TextField),
);

Future<void> askChat(WidgetTester tester, String prompt) async {
  await tester.enterText(chatInput, prompt);
  await tester.pump();
  await tester.tap(find.byTooltip('发送'));
  await tester.pump();
}
