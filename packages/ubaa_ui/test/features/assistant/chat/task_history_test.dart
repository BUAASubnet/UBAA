import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';

import 'harness.dart';

class _HistoryService extends ChatTestService implements AiHistoryActions {
  final checks = <AiHistoryCardKey>[];
  bool changed = false;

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
      subtitle: null,
      badge: null,
      notArranged: false,
      remaining: null,
      available: null,
      restriction: null,
      recording: null,
    ),
  ],
  coverage: kind == AiHistoryCardKind.exams ? AiTaskCoverage.partial : null,
  linked: kind == AiHistoryCardKind.todo,
);

void main() {
  testWidgets('回答下方默认显示三条，展开后可查看时段和余下座位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await askChat(tester, '查空位');
    final emit = service.lastTools!.onTask;
    emit(
      AiReadCard((
        kind: AiHistoryCardKind.seats,
        linked: false,
        coverage: AiTaskCoverage.complete,
        fetchedAtMs: 123,
        rows: [
          for (final number in [1, 2, 3, 4])
            (
              title: '座位 $number',
              reference: null,
              date: null,
              start: agendaTime(DateTime.utc(2026, 12, 12, 8)),
              end: agendaTime(DateTime.utc(2026, 12, 12, 10)),
              subtitle: null,
              badge: null,
              notArranged: false,
              remaining: null,
              available: true,
              restriction: null,
              recording: null,
            ),
        ],
      )),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.finished, hasMessage: true));
    await replyToChat(tester, service, '共四个座位');
    expect(find.textContaining('本轮未办理业务'), findsNothing);
    expect(find.text('可预约'), findsNWidgets(3));
    expect(find.text('座位 4'), findsNothing);
    await tapChatText(tester, '展开其余 1 条');
    expect(find.text('座位 4'), findsOneWidget);
    expect(find.text('12-12 08:00–10:00'), findsNWidgets(4));
    await tapChatText(tester, '收起');
    expect(find.text('座位 4'), findsNothing);
  });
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

  testWidgets('原服务仍可选时使用当前服务直接续聊', (tester) async {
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
    expect(service.recipients, [secondaryProfile.id]);
    expect(service.prompts, ['这周还有什么？']);
    expect(service.ids, ['old']);
    await replyToChat(tester, service, '回答');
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
    expect(find.text('考试'), findsOneWidget);
    expect(find.text('获取于 12-12 14:30'), findsNWidgets(2));
    expect(find.text('仅部分数据'), findsOneWidget);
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
    await pressChatButton(tester, '临时对话');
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
