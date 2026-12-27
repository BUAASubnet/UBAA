import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/state_panel.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/history.dart';
import 'package:ubaa_app/src/ui/features/assistant/memories.dart';
import 'package:ubaa_app/src/ui/features/assistant/settings.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/theme.dart';

import 'chat/harness.dart';

final class _PendingAiService extends ChatTestService {
  Completer<List<AiModelProfile>>? pendingProfiles;
  Completer<List<AiConversation>>? pendingConversations;

  @override
  Future<List<AiModelProfile>> profiles() =>
      pendingProfiles?.future ?? super.profiles();

  @override
  Future<List<AiConversation>> conversations() =>
      pendingConversations?.future ?? super.conversations();
}

final class _ControllableMemories implements AiMemoryService {
  final items = <AiMemory>[];
  Completer<List<AiMemory>>? pendingRead;
  Object? readError;

  @override
  Future<List<AiMemory>> read() async {
    if (pendingRead case final pending?) return pending.future;
    if (readError case final error?) throw error;
    return List.of(items);
  }

  @override
  Future<void> save({String? id, required String content}) async {
    items.removeWhere((item) => item.id == id);
    items.add(
      AiMemory(
        id: id ?? 'm-${items.length}',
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

void _usePhoneViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _expectTopAlignedLoading(WidgetTester tester, String pageName) {
  final placeholder = find.byType(LoadingPlaceholder);
  expect(
    placeholder,
    findsOneWidget,
    reason: '$pageName 应展示 LoadingPlaceholder',
  );
  final bar = find.descendant(
    of: placeholder,
    matching: find.byType(LinearProgressIndicator),
  );
  expect(bar, findsOneWidget, reason: '$pageName 应渲染线性进度条');
  final rect = tester.getRect(bar);
  expect(rect.height, closeTo(4.0, 0.5), reason: '$pageName 进度条高度应为 4px');
  expect(
    rect.top,
    lessThan(140),
    reason: '$pageName 加载条必须贴顶对齐，不能垂直居中在 844px 视口中间',
  );
}

void main() {
  testWidgets('助手 4 个独立页首次加载进度条均贴顶而非垂直居中', (tester) async {
    _usePhoneViewport(tester);

    // 1. 聊天页
    final chatService = _PendingAiService()
      ..pendingProfiles = Completer<List<AiModelProfile>>();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiChatPage(service: chatService),
      ),
    );
    await tester.pump();
    _expectTopAlignedLoading(tester, 'AiChatPage');

    // 2. 记忆页
    final memories = _ControllableMemories()
      ..pendingRead = Completer<List<AiMemory>>();
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiMemoriesPage(service: memories, generation: generation),
      ),
    );
    await tester.pump();
    _expectTopAlignedLoading(tester, 'AiMemoriesPage');

    // 3. 历史对话页
    final historyService = _PendingAiService()
      ..pendingConversations = Completer<List<AiConversation>>();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiHistoryPage(
          service: historyService,
          generation: generation,
          currentId: null,
          onCurrentChanged: (_) {},
        ),
      ),
    );
    await tester.pump();
    _expectTopAlignedLoading(tester, 'AiHistoryPage');

    // 4. 模型服务设置页
    final settingsService = _PendingAiService()
      ..pendingProfiles = Completer<List<AiModelProfile>>();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiSettingsPage(service: settingsService),
      ),
    );
    await tester.pump();
    _expectTopAlignedLoading(tester, 'AiSettingsPage');
  });

  testWidgets('记忆页初次读取失败不并排展示清空按钮，已有数据后刷新失败保留列表并支持行内重试', (tester) async {
    final memories = _ControllableMemories()
      ..readError = const AiException('读取本机记忆失败');
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiMemoriesPage(service: memories, generation: generation),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(UiStatePanel), findsOneWidget);
    expect(find.text('读取本机记忆失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('清空记忆'), findsNothing);

    // 恢复读取，加载已有记忆
    memories
      ..readError = null
      ..items.add(
        AiMemory(id: 'm1', content: '保留已加载的记忆', updatedAt: DateTime(2026)),
      );
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('保留已加载的记忆'), findsOneWidget);

    // 后续写入后重载失败：仍保留已有列表并给出行内重试
    memories.readError = const AiException('暂时无法刷新记忆');
    await tester.tap(find.byTooltip('删除记忆'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认删除'));
    await tester.pumpAndSettle();

    expect(find.text('保留已加载的记忆'), findsOneWidget);
    expect(find.byType(UiInlineRetry), findsOneWidget);
    expect(find.text('暂时无法刷新记忆'), findsOneWidget);

    // 重试后同步为最新空态
    memories.readError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.byType(UiInlineRetry), findsNothing);
    expect(find.text('还没有个人记忆'), findsOneWidget);
  });

  testWidgets('待办修改弹窗在窄屏下超长关联课程名不溢出且正常回传修改结果', (tester) async {
    _usePhoneViewport(tester);
    final service = ChatTestService();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiChatPage(service: service),
      ),
    );
    await tester.pumpAndSettle();

    await askChat(tester, '记一个作业待办');
    AiApprovalDecision? decided;
    service.lastTools!.onTask(
      AiTaskApproval.structured(
        operation: '新建待办',
        accept: '添加待办',
        reject: '取消',
        items: const [
          AiApprovalItem(
            target: '提交课程实验报告',
            consequence: '创建待办',
            tool: 'agenda_manage',
            isLocal: true,
            agenda: AiAgendaProposal(
              action: 'create',
              isTask: true,
              title: '提交课程实验报告',
              start: '2026-12-29T00:00:00',
              courseName: '计算机系统结构与编译原理综合实验设计课程（2026秋季强化班）',
            ),
          ),
        ],
        respondDecision: (value) => decided = value,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.widgetWithText(TextField, '提交课程实验报告'),
      '提交最终实验报告',
    );
    await tester.tap(find.text('应用修改'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('提交最终实验报告'), findsOneWidget);

    await tester.tap(find.text('添加待办'));
    await tester.pump();
    expect(decided?.approved, isTrue);
    expect(decided?.edits.single.title, '提交最终实验报告');
  });
}
