import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_domain/ai_endpoint.dart';
import 'package:ubaa_ui/src/features/assistant/controls.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/features/assistant/settings.dart';
import 'package:ubaa_ui/src/theme.dart';

part 'memory_cases.dart';
part 'settings_connection_cases.dart';
part 'settings_permission_cases.dart';
part 'settings_setup_cases.dart';
part 'settings_validation_cases.dart';
part 'sync_cases.dart';
part 'study_cases.dart';

const _first = AiModelProfile(
  id: 'one',
  name: '常用服务',
  baseUrl: 'https://one.example.org/v1',
  model: 'model-a',
  fullAccess: true,
);
const _second = AiModelProfile(
  id: 'two',
  name: '备用服务',
  baseUrl: 'https://two.example.org',
  model: 'model-b',
);

class _Service implements AiService {
  @override
  bool sensitiveInput(String text) => text.contains('演示凭据值');
  @override
  final _Sync sync = _Sync();
  @override
  final _Memories memories = _Memories();
  final items = <AiModelProfile>[];
  final saves = <(AiModelProfile, String?)>[];
  final tests = <(AiModelProfile, String?)>[];
  AiCapabilities result = (
    streaming: true,
    tools: true,
    nonStreaming: false,
    structuredOutput: null,
    streamIssue: null,
    toolIssue: null,
  );
  final lists = <(AiModelProfile, String?)>[];
  final requests = <AiRequestCancellation>[];
  final questions = <(String, AiModelProfile)>[];
  List<String> models = ['small-local', 'long-model-name'];
  Object? listError;
  final selections = <String>[];
  final deletions = <String>[];
  Object? loadError, testError, saveError;
  Completer<void>? pending;

  @override
  Future<List<AiModelProfile>> profiles() async {
    if (loadError case final error?) throw error;
    return List.of(items);
  }

  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    saves.add((profile, apiKey));
    if (saveError case final error?) throw error;
    final index = items.indexWhere((item) => item.id == profile.id);
    if (index >= 0) {
      items[index] = profile;
    } else {
      items.insert(
        0,
        AiModelProfile(
          id: 'new-${items.length}',
          name: profile.name,
          baseUrl: profile.baseUrl,
          model: profile.model,
          dialect: profile.dialect,
          permissions: profile.permissions,
          probe: profile.probe,
        ),
      );
    }
  }

  @override
  Future<List<String>> listModels(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) async {
    lists.add((profile, apiKey));
    requests.add(cancellation!);
    if (listError case final error?) throw error;
    await pending?.future;
    return models;
  }

  @override
  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) async {
    requests.add(cancellation!);
    tests.add((profile, apiKey));
    if (testError case final error?) throw error;
    await pending?.future;
    return result;
  }

  @override
  Future<void> select(String id) async {
    selections.add(id);
    items.insert(0, items.removeAt(items.indexWhere((item) => item.id == id)));
  }

  @override
  Future<void> delete(String id) async {
    deletions.add(id);
    items.removeWhere((item) => item.id == id);
  }

  @override
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  }) => throw UnimplementedError();
  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) {
    questions.add((prompt, expectedProfile));
    return Stream.value('首问已收到');
  }

  @override
  Future<List<AiConversation>> conversations() => throw UnimplementedError();
  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    expect(serviceId, items.first.id);
    return 'conversation';
  }

  @override
  Future<List<String>> searchMessages(String query) =>
      throw UnimplementedError();
  @override
  Future<AiPreview> messages(String id) => throw UnimplementedError();
  @override
  Future<void> renameConversation(String id, String title) =>
      throw UnimplementedError();
  @override
  Future<void> deleteConversation(String id) => throw UnimplementedError();
  @override
  Future<void> clearConversations() => throw UnimplementedError();
  int localClears = 0;
  Object? clearError;
  @override
  Future<void> clearLocalData() async {
    localClears++;
    if (clearError case final error?) throw error;
    sync.actions.add('本机');
    sync.enabled = false;
    items.clear();
    await memories.setEnabled(false);
    await memories.clear();
  }

  @override
  void resetTemporary() => throw UnimplementedError();
}

Future<void> _mount(WidgetTester tester, _Service service) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiSettingsPage(service: service),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> _fill(WidgetTester tester, String label, String value) async {
  final target = _field(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.enterText(target, value);
  await tester.pumpAndSettle();
}

void main() {
  _memoryTests();
  _studyTests();
  _syncTests();
  testWidgets('启用前说明同步范围，取消不访问云盘', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('助手加密同步'));
    await _tap(tester, find.text('启用同步'));
    expect(find.textContaining('临时对话'), findsWidgets);
    expect(find.textContaining('目标进度'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(find.text('手动同步'), findsNothing);
    expect(service.sync.actions, isEmpty);
  });
  testWidgets('没有模型服务也能管理个人记忆，初次打开默认关闭', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    expect(find.text('使用个人记忆'), findsOneWidget);
    expect(find.text('添加记忆'), findsNothing);
    expect(service.tests, isEmpty);
  });

  _serviceListTests();
  _setupTests();
  _permissionTests();
  _connectionTests();
  _validationTests();
}

void _serviceListTests() {
  testWidgets('按首项标记当前服务，切换与删除后重新读取列表', (tester) async {
    final service = _Service()..items.addAll([_first, _second]);
    await _mount(tester, service);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '常用服务')).selected,
      isTrue,
    );
    await _tap(tester, find.text('备用服务'));
    expect(service.selections, ['two']);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '备用服务')).selected,
      isTrue,
    );
    await _tap(tester, find.byTooltip('编辑服务').first);
    await tester.scrollUntilVisible(
      find.text('删除服务'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await _tap(tester, find.text('删除服务'));
    await _tap(tester, find.text('取消'));
    expect(service.deletions, isEmpty);
    await _tap(tester, find.text('删除服务'));
    expect(find.textContaining('保留本机历史对话'), findsOneWidget);
    await _tap(tester, find.text('确认删除'));
    expect(service.deletions, ['two']);
    expect(find.text('备用服务'), findsNothing);
    expect(service.tests, isEmpty);
  });
}
