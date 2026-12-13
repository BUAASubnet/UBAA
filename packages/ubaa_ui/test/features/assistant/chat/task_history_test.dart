import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';

import 'harness.dart';

class _HistoryService extends ChatTestService implements AiHistoryActions {
  final checks = <AiHistoryCardKey>[];
  final queries = <AiHistoryCardKey>[];
  Completer<AiTaskCard>? pending;
  bool changed = false;

  @override
  Future<AiTaskCard> refreshHistoryCard(
    AiHistoryCardKey key, {
    required AiModelProfile expectedProfile,
  }) async {
    queries.add(key);
    expect(expectedProfile, same(primaryProfile));
    if (changed) throw const AiException('对话已变化，请重新打开。');
    if (pending case final request?) return request.future;
    return _fresh();
  }

  @override
  Future<AgendaItem> recheckHistoryItem(
    AiHistoryCardKey key, {
    required AiModelProfile expectedProfile,
  }) async {
    checks.add(key);
    expect(expectedProfile, same(primaryProfile));
    if (changed) throw const AiException('原事项已变化，请重新选择。');
    final time = agendaTime(DateTime.utc(2026, 12, 20, 10));
    return AgendaItem(
      id: 'local-item',
      content: AgendaContent(
        kind: AgendaKind.task,
        title: '复习数据结构',
        allDay: false,
        due: time,
      ),
      exdates: const [],
      overrides: const [],
      completions: const [],
      createdAt: time,
      updatedAt: time,
      locallyModified: false,
    );
  }
}

AiTaskCard _fresh() => (
  queryId: 99,
  kind: AiTaskRead.exams,
  resolvedRoute: ConnectionMode.direct,
  coverage: AiTaskCoverage.complete,
  fetchedAtMs: DateTime.utc(2026, 12, 13, 4, 30).millisecondsSinceEpoch,
  sources: const <AiTaskEvidence>[],
  rows: [
    (
      title: '最新考试安排',
      date: '2026-12-22',
      start: null,
      end: null,
      notArranged: false,
      remaining: null,
      available: null,
      restriction: null,
      reference: null,
    ),
  ],
);

AiHistoryCard _card(AiHistoryCardKind kind) => (
  kind: kind,
  fetchedAtMs: DateTime.utc(2026, 12, 12, 6, 30).millisecondsSinceEpoch,
  rows: [
    (
      title: kind == AiHistoryCardKind.todo ? '复习计划' : '期末考试',
      reference: null,
      date: '2026-12-21',
      start: null,
      end: null,
      notArranged: false,
      remaining: null,
      available: null,
      restriction: null,
    ),
  ],
  coverage: kind == AiHistoryCardKind.exams ? AiTaskCoverage.partial : null,
  refreshable: kind == AiHistoryCardKind.exams,
  linked: kind == AiHistoryCardKind.todo,
);

void main() {
  testWidgets('无回执的待核对、待审核、旧办理及普通历史均只允许复制，不从正文恢复重试', (tester) async {
    for (final answer in ['办理结果待核对。', '预约待审核。', '本机办理结果', '我只查过课表']) {
      final service = ChatTestService()..history.add(chatItem('old', '原对话'));
      service.records['old'] = [
        const AiMessage(text: '代办请求', fromUser: true),
        AiMessage(text: answer, fromUser: false),
      ];
      await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
      await tester.pumpAndSettle();
      await pressChatButton(tester, '历史对话');
      await tapChatText(tester, '原对话');
      expect(find.byTooltip('复制提问'), findsOneWidget);
      expect(find.byTooltip('重新提问'), findsNothing);
      expect(find.text('编辑后重试'), findsNothing);
      expect(find.text('改用临时对话'), findsNothing);
      expect(tester.widget<TextField>(chatInput).controller!.text, isEmpty);
      expect(service.prompts, isEmpty);
    }
  });

  testWidgets('原服务仍可选时同意外发前可切回，保留草稿并等用户发送', (tester) async {
    final service = ChatTestService()
      ..items = [secondaryProfile, primaryProfile]
      ..history.add(chatItem('old', '备考'));
    service.records['old'] = const [
      AiMessage(text: '查考试', fromUser: true),
      AiMessage(text: '上次回答', fromUser: false),
    ];
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '历史对话');
    await tapChatText(tester, '备考');
    await askChat(tester, '这周还有什么？');
    await tester.pumpAndSettle();
    await tapChatText(tester, '切回原服务继续');
    expect(service.items.first, primaryProfile);
    expect(service.prompts, isEmpty);
    expect(service.grants, isEmpty);
    expect(tester.widget<TextField>(chatInput).controller!.text, '这周还有什么？');
    await pressChatButton(tester, '发送');
    expect(service.prompts, ['这周还有什么？']);
    expect(service.ids, ['old']);
    expect(service.grants, isEmpty);
    await replyToChat(tester, service, '回答');
  });
  testWidgets('点刷新只替换展示快照，再次刷新仍用原卡定位，失败保留最新资料', (tester) async {
    final service = _HistoryService()
      ..history.add(chatItem('original', '考试安排'));
    service.records['original'] = [
      const AiMessage(text: '考试', fromUser: true),
      AiMessage(
        text: '',
        fromUser: false,
        cards: [_card(AiHistoryCardKind.exams)],
      ),
    ];
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '历史对话');
    await tapChatText(tester, '考试安排');
    expect(service.queries, isEmpty);
    expect(find.text('期末考试'), findsOneWidget);
    await tapChatText(tester, '刷新');
    expect(find.text('最新考试安排'), findsOneWidget);
    expect(find.text('期末考试'), findsNothing);
    expect(
      find.textContaining('获取于 2026-12-13 12:30 · 完整 · 直连'),
      findsOneWidget,
    );
    service.changed = true;
    await tapChatText(tester, '刷新');
    const key = (conversationId: 'original', revision: 17, turn: 0, card: 0);
    expect(service.queries, [key, key]);
    expect(find.text('对话已变化，请重新打开。'), findsOneWidget);
    expect(find.text('最新考试安排'), findsOneWidget);
    expect(service.prompts, isEmpty);
    expect(service.grants, isEmpty);
    expect(service.messageReads, 1);
  });

  testWidgets('刷新中换账号，旧卡即使同名同号也不交付', (tester) async {
    final request = Completer<AiTaskCard>();
    final first = _HistoryService()..pending = request;
    final second = _HistoryService();
    Future<void> open(_HistoryService service) async {
      service.history.add(chatItem('same', '考试安排'));
      service.records['same'] = [
        const AiMessage(text: '考试', fromUser: true),
        AiMessage(
          text: '',
          fromUser: false,
          cards: [_card(AiHistoryCardKind.exams)],
        ),
      ];
      await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
      await tester.pumpAndSettle();
      await pressChatButton(tester, '历史对话');
      await tapChatText(tester, '考试安排');
    }

    await open(first);
    await tapChatText(tester, '刷新');
    expect(first.queries, hasLength(1));
    await open(second);
    request.complete(_fresh());
    await tester.pumpAndSettle();
    expect(find.text('期末考试'), findsOneWidget);
    expect(find.text('最新考试安排'), findsNothing);
    expect(second.queries, isEmpty);
    expect(second.prompts, isEmpty);
  });

  testWidgets('重开历史保留来源和快照，按原修订、问答和卡片序号复查事项', (tester) async {
    final service = _HistoryService()..history.add(chatItem('original', '备考'));
    service.records['original'] = [
      const AiMessage(text: '课程安排', fromUser: true),
      const AiMessage(text: '首轮回答', fromUser: false),
      const AiMessage(text: '查考试后创建待办', fromUser: true),
      AiMessage(
        text: '',
        fromUser: false,
        cards: [_card(AiHistoryCardKind.exams), _card(AiHistoryCardKind.todo)],
      ),
    ];
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '历史对话');
    expect(find.textContaining('常用服务'), findsOneWidget);
    await tapChatText(tester, '备考');
    expect(find.text('历史记录 · 考试'), findsOneWidget);
    expect(find.textContaining('获取于 2026-12-12 14:30 · 仅部分数据'), findsOneWidget);
    expect(find.text('复习计划'), findsOneWidget);
    expect(find.text('确认创建待办'), findsNothing);
    expect(service.checks, isEmpty);
    await tapChatText(tester, '刷新原事项');
    expect(service.checks.single, (
      conversationId: 'original',
      revision: 17,
      turn: 1,
      card: 1,
    ));
    expect(find.textContaining('复习数据结构'), findsOneWidget);
    service.changed = true;
    await tapChatText(tester, '刷新原事项');
    expect(find.textContaining('原事项已变化'), findsOneWidget);
    expect(find.textContaining('复习数据结构'), findsNothing);
    expect(find.text('复习计划'), findsOneWidget);
    expect(service.prompts, isEmpty);
    expect(service.messageReads, 1);
  });

  testWidgets('临时会话打开历史再返回保留原回答和草稿', (tester) async {
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await tapChatText(tester, '临时对话');
    await askChat(tester, '第一问');
    await replyToChat(tester, service, '首轮回答');
    await tester.enterText(chatInput, '第二问');
    final resets = service.resets;
    await pressChatButton(tester, '历史对话');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(service.resets, resets);
    expect(find.text('第一问'), findsOneWidget);
    expect(tester.widget<TextField>(chatInput).controller!.text, '第二问');
    expect(service.ids, [null]);
  });
}
