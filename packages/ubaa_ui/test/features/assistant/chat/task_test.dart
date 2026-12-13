import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/chat_composer.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';

import 'harness.dart';

Future<ChatTestService> _ask(WidgetTester tester, String prompt) async {
  final service = ChatTestService();
  await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
  await tester.pumpAndSettle();
  await askChat(tester, prompt);
  return service;
}

AiTaskRow _loan(String ref, String title) => (
  title: title,
  reference: ref,
  date: '2026-12-19',
  remaining: 1,
  start: null,
  end: null,
  notArranged: false,
  available: null,
  restriction: null,
);

AiTaskDelivery _books(String first) => AiTaskDelivery(
  [
    (
      queryId: 2,
      kind: AiTaskRead.loans,
      resolvedRoute: ConnectionMode.direct,
      coverage: AiTaskCoverage.complete,
      fetchedAtMs: DateTime.utc(2026, 12, 13, 1).millisecondsSinceEpoch,
      rows: [_loan('a', first), _loan('b', '编译原理')],
      sources: const <AiTaskEvidence>[],
    ),
  ],
  (
    nextExam: '2026-12-20',
    nextExamStart: null,
    boundary: '2026-12-20',
    loans: const {'a': AiTaskFinding.eligible, 'b': AiTaskFinding.eligible},
    venues: const <String, AiTaskFinding>{},
  ),
);

Future<void> _end(WidgetTester tester, ChatTestService service) async {
  await service.output.close();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('办理任务同时展示核对清单与学校给出的拒绝原因', (tester) async {
    final service = await _ask(tester, '帮我办理');
    final tools = service.lastTools!;
    tools.onTask!(const AiTaskProgress(AiTaskPhase.checking));
    tools.onCard(
      const AiToolCard(
        title: '我的预约',
        range: '首页',
        rows: [
          (title: '模拟研讨室', location: null, timing: '12:00', source: '待审批'),
        ],
        coverage: [],
        unknown: true,
        note: '请在我的预约中核对。',
      ),
    );
    tools.onCard(
      const AiToolCard(
        title: '学校未接受续借',
        range: '',
        rows: [],
        coverage: [],
        unknown: false,
        note: '已达到续借次数上限',
      ),
    );
    tools.onTask!(const AiTaskFinished(stop: AiTaskStop.unknown));
    await _end(tester, service);
    expect(find.textContaining('已达到续借次数上限'), findsOneWidget);
    expect(find.textContaining('模拟研讨室'), findsOneWidget);
  });
  for (final example in ['下一场考试前会到期的书还有几本？', '查明天的课表和考试']) {
    testWidgets('首问“$example”只填草稿，确认发送走组合只读入口', (tester) async {
      final service = ChatTestService()
        ..items = [
          primaryProfile.copyWith(
            permissions: AiProfilePermissions(categories: aiTaskCategories),
          ),
        ];
      await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
      await tester.pumpAndSettle();
      await tapChatText(tester, example);
      expect(service.prompts, isEmpty);
      expect(tester.widget<TextField>(chatInput).controller!.text, example);
      await pressChatButton(tester, '发送');
      final tools = service.lastTools!;
      expect(service.prompts, [example]);
      expect(tools.readOnly, isTrue);
      expect(tools.onTask, isNotNull);
      expect(tools.business, isNull);
      expect(tools.onBusiness, isNull);
      expect(tools.campusQuery, isFalse);
      expect(tools.record, isNull);
      expect(tools.recall, isNull);
      expect(tools.notice, isNull);
      expect(tools.agenda?.selection, isNull);
      tools.onTask!(const AiTaskFinished(stop: AiTaskStop.finished));
      await _end(tester, service);
    });
  }
  testWidgets('同轮更新来源、选择具体借阅、独立确认和核实，保留说明与实际计量', (tester) async {
    final service = await _ask(tester, '续借考试前到期的图书');
    final emit = service.lastTools!.onTask!;
    service.output.add('这里是本轮说明');
    await tester.pump();
    emit(_books('旧标题'));
    emit(_books('操作系统'));
    final choices = <String?>[];
    emit(AiTaskSelection(['b', 'a'], choices.add));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('旧标题'), findsNothing);
    expect(find.textContaining('直连 · 获取于 2026-12-13 09:00'), findsOneWidget);
    expect(find.textContaining('已核实续借生效'), findsNothing);
    await tester.tap(
      find.widgetWithText(ActionChip, '编译原理\n应还 2026-12-19 · 剩余续借 1 次'),
    );
    await tester.pump();
    expect(choices, ['b']);
    final answers = <bool>[];
    emit(AiTaskConfirmation(AiTaskAction.renew, 'b', null, answers.add));
    await tester.pumpAndSettle();
    expect(answers, isEmpty);
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认续借'),
    );
    confirm.onPressed!();
    confirm.onPressed!();
    expect(answers, [true]);
    emit(
      const AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.renew,
        reference: 'b',
        status: AiTaskWriteStatus.possiblySent,
      ),
    );
    emit(const AiTaskProgress(AiTaskPhase.checking));
    await tester.pumpAndSettle();
    expect(find.textContaining('待核对'), findsOneWidget);
    expect(find.textContaining('已核实续借生效'), findsNothing);
    emit(
      const AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.renew,
        reference: 'b',
        resolvedRoute: ConnectionMode.direct,
        status: AiTaskWriteStatus.verified,
        dueDate: '2027-01-15',
      ),
    );
    emit(const AiTaskUsage(requests: 2, tools: 3, inputTokens: 42));
    emit(const AiTaskFinished(stop: AiTaskStop.finished, historySaved: false));
    await _end(tester, service);
    expect(find.textContaining('待核对'), findsNothing);
    expect(find.textContaining('已核实续借生效'), findsOneWidget);
    expect(find.textContaining('2027-01-15'), findsOneWidget);
    expect(find.textContaining('本轮未保存到历史'), findsOneWidget);
    expect(find.textContaining('这里是本轮说明', findRichText: true), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    await tapChatText(tester, '本轮用量');
    expect(find.textContaining('模型请求 2 次 · 工具调用 3 次'), findsOneWidget);
    expect(find.textContaining('输入 42 Token'), findsOneWidget);
    expect(find.textContaining('输出 0 Token'), findsNothing);
    expect(service.prompts, hasLength(1));
  });

  for (final (label, choice) in [
    ('仅本次', AiTaskPermissionChoice.once),
    ('不允许', AiTaskPermissionChoice.deny),
    ('始终允许', AiTaskPermissionChoice.always),
  ]) {
    testWidgets('内联权限：$label 只回应当前类别，保存后不自动重发', (tester) async {
      final service = await _ask(tester, '查看借阅');
      final answers = <AiTaskPermissionChoice>[];
      final emit = service.lastTools!.onTask!;
      emit(AiTaskPermission(AiDataCategory.loans, answers.add));
      await tester.pumpAndSettle();
      expect(find.textContaining('常用服务（one.example.org）'), findsOneWidget);
      expect(find.textContaining('图书借阅'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      await tapChatText(tester, label);
      expect(answers, [choice]);
      expect(find.text('仅本次'), findsNothing);
      if (choice == AiTaskPermissionChoice.always) {
        expect(find.textContaining('已始终允许'), findsNothing);
        emit(const AiTaskPermissionSaved(AiDataCategory.loans));
        emit(_books('组成原理'));
        emit(AiTaskPermission(AiDataCategory.calendar, answers.add));
        await tester.pumpAndSettle();
        expect(find.textContaining('已始终允许图书借阅'), findsOneWidget);
        expect(find.text('允许使用课表与考试？'), findsOneWidget);
        expect(find.text('组成原理'), findsOneWidget);
        expect(service.output.hasListener, isTrue);
        await tapChatText(tester, '仅本次');
        expect(answers, [choice, AiTaskPermissionChoice.once]);
        final confirmed = <bool>[];
        emit(AiTaskConfirmation(AiTaskAction.renew, 'a', null, confirmed.add));
        await tester.pumpAndSettle();
        await tapChatText(tester, '不办理');
        expect(confirmed, [false]);
        emit(
          const AiTaskFinished(stop: AiTaskStop.cancelled, historySaved: true),
        );
      } else if (choice == AiTaskPermissionChoice.once) {
        emit(_books('组成原理'));
      } else {
        emit(const AiTaskFinished(stop: AiTaskStop.denied));
      }
      await _end(tester, service);
      expect(find.textContaining('没有收到回答'), findsNothing);
      final composer = tester.widget<AiChatComposer>(
        find.byType(AiChatComposer),
      );
      expect(
        composer.profiles.first.permissions?.categories,
        choice == AiTaskPermissionChoice.always ? {AiDataCategory.loans} : null,
      );
      expect(composer.profiles.last.permissions, isNull);
      if (choice == AiTaskPermissionChoice.always) {
        expect(find.textContaining('重新发起'), findsNothing);
        expect(service.streams, hasLength(1));
      }
      expect(service.prompts, ['查看借阅']);
    });
  }

  testWidgets('发新消息先撤下旧步骤并等待取消，旧事件和旧按钮均失效', (tester) async {
    final service = await _ask(tester, '续借一本书');
    final first = service.output;
    final gate = Completer<void>();
    first.onCancel = () => gate.future;
    final emit = service.lastTools!.onTask!;
    final answers = <bool>[];
    emit(_books('程序设计'));
    emit(AiTaskConfirmation(AiTaskAction.renew, 'a', null, answers.add));
    await tester.pumpAndSettle();
    final stale = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认续借'),
    );
    await askChat(tester, '只看课表');
    expect(first.hasListener, isFalse);
    expect(service.prompts, hasLength(1));
    expect(find.text('确认续借'), findsNothing);
    expect(find.text('已停止，未提交。'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    stale.onPressed!();
    emit(AiTaskPermission(AiDataCategory.loans, (_) => fail('不能续接旧步骤')));
    await tester.pump();
    expect(answers, isEmpty);
    expect(find.text('仅本次'), findsNothing);
    expect(service.prompts, ['续借一本书', '只看课表']);
    await replyToChat(tester, service, '新回答');
  });

  testWidgets('预约已核实但待办未执行，后续失败不重发已提交操作', (tester) async {
    final service = await _ask(tester, '预约后建待办');
    final emit = service.lastTools!.onTask!;
    emit(
      const AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.reserve,
        status: AiTaskWriteStatus.verified,
        resolvedRoute: ConnectionMode.webvpn,
        orderId: 42,
      ),
    );
    emit(
      const AiTaskReceipt(
        index: 1,
        kind: AiTaskAction.todo,
        status: AiTaskWriteStatus.notExecuted,
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.conflict));
    await _end(tester, service);
    expect(find.textContaining('已核实预约成立'), findsOneWidget);
    expect(find.text('办理路线：WebVPN'), findsOneWidget);
    expect(find.text('订单号：42'), findsOneWidget);
    expect(find.text('创建待办回执 · 未执行'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(find.text('编辑后重试'), findsNothing);
    expect(service.prompts, hasLength(1));
  });

  testWidgets('提交后断流只核对，不展示自动重发和改用临时对话', (tester) async {
    final service = await _ask(tester, '预约');
    final emit = service.lastTools!.onTask!;
    emit(
      const AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.reserve,
        status: AiTaskWriteStatus.possiblySent,
        outcome: AiTaskOutcome.submitted,
      ),
    );
    emit(const AiTaskProgress(AiTaskPhase.checking));
    service.output.addError(const AiException('请重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已提交，待核对'), findsOneWidget);
    expect(find.textContaining('订单号'), findsNothing);
    expect(find.text('请重试'), findsNothing);
    expect(find.text('改用临时对话'), findsNothing);
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(service.prompts, hasLength(1));
  });

  testWidgets('同号主动登录携原事件换绑，保留订阅，原表单不切换为独立办理', (tester) async {
    final first = ChatTestService();
    final next = ChatTestService();
    AiTaskAuthentication? request;
    Future<void> mount(ChatTestService service) async {
      await tester.pumpWidget(
        MaterialApp(
          home: AssistantEntry(
            service: service,
            onTaskLogin: (_, event) => request = event,
            child: Scaffold(body: Builder(builder: AssistantEntry.home)),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount(first);
    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '查考试');
    final tools = first.lastTools!;
    final auth = AiTaskAuthentication(
      cancel: () => fail('不应取消'),
      continuesWith: (service) => identical(service, next),
    );
    tools.onTask!(auth);
    await tester.pumpAndSettle();
    await tapChatText(tester, '重新登录');
    expect(request, same(auth));
    tools.onTask!(_books('换绑后的候选'));
    await mount(next);
    expect(first.output.hasListener, isTrue);
    tools.onBusiness!();
    tools.onTask!(const AiTaskFinished(stop: AiTaskStop.finished));
    await _end(tester, first);
    expect(find.text('换绑后的候选'), findsOneWidget);
    expect(find.textContaining('本机办理结果'), findsNothing);
    expect(next.prompts, isEmpty);
  });
}
