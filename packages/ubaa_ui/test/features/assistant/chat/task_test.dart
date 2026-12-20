import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';

import 'harness.dart';

Future<ChatTestService> _ask(WidgetTester tester, String prompt) async {
  final service = ChatTestService();
  await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
  await tester.pumpAndSettle();
  await askChat(tester, prompt);
  return service;
}

AiToolCard _books(String title) => AiToolCard(
  title: title,
  range: '',
  rows: const [],
  coverage: const [],
  unknown: false,
);
Future<void> _end(WidgetTester tester, ChatTestService service) async {
  await service.output.close();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('澄清卡点选后回复并关闭，不出现办理确认', (tester) async {
    final service = await _ask(tester, '找个教室');
    final answers = <String?>[];
    service.lastTools!.onTask(
      AiTaskQuestion(
        question: '哪个校区？',
        options: const ['学院路', '沙河'],
        allowCustom: true,
        respond: answers.add,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('确认办理'), findsNothing);
    await tapChatText(tester, '沙河');
    expect(answers, ['沙河']);
    await _end(tester, service);
  });
  testWidgets('办理任务同时展示核对清单与学校给出的拒绝原因', (tester) async {
    final service = await _ask(tester, '帮我办理');
    final tools = service.lastTools!;
    tools.onTask(const AiTaskProgress(AiTaskPhase.checking));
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
    tools.onTask(const AiTaskFinished(stop: AiTaskStop.unknown));
    await _end(tester, service);
    expect(find.textContaining('已达到续借次数上限'), findsOneWidget);
    expect(find.textContaining('模拟研讨室'), findsOneWidget);
  });
  for (final example in ['下一场考试前会到期的书还有几本？', '查明天的课表和考试']) {
    testWidgets('首问“$example”只填草稿，确认发送走组合只读入口', (tester) async {
      final service = ChatTestService()..items = [primaryProfile];
      await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
      await tester.pumpAndSettle();
      await tapChatText(tester, example);
      expect(service.prompts, isEmpty);
      expect(tester.widget<TextField>(chatInput).controller!.text, example);
      await pressChatButton(tester, '发送');
      final tools = service.lastTools!;
      expect(service.prompts, [example]);
      expect(tools.readOnly, isTrue);

      expect(tools.onBusiness, isNull);

      expect(tools.notice, isNull);
      expect(tools.agenda?.selection, isNull);
      tools.onTask(const AiTaskFinished(stop: AiTaskStop.finished));
      await _end(tester, service);
    });
  }
  testWidgets('确认只消费一次，回执状态更新保留流式说明与实际用量', (tester) async {
    final service = await _ask(tester, '续借一本书');
    final emit = service.lastTools!.onTask;
    service.output.add('这里是本轮说明');
    final answers = <bool>[];
    emit(AiTaskApproval('续借', '编译原理，消耗一次续借机会', answers.add));
    await tester.pumpAndSettle();
    expect(find.textContaining('消耗一次续借机会'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认办理'),
    );
    confirm.onPressed!();
    confirm.onPressed!();
    expect(answers, [true]);
    emit(
      AiLedgerReceipt(
        BigInt.one,
        'renew_library_loans',
        '编译原理',
        AiLedgerState.uncertain,
        null,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('结果未知'), findsWidgets);
    emit(
      AiLedgerReceipt(
        BigInt.one,
        'renew_library_loans',
        '编译原理 2027-01-15',
        AiLedgerState.succeeded,
        null,
      ),
    );
    emit(const AiTaskUsage(requests: 2, tools: 3, inputTokens: 42));
    emit(const AiTaskFinished(stop: AiTaskStop.finished, historySaved: false));
    await _end(tester, service);
    expect(find.textContaining('待核对'), findsNothing);
    expect(find.textContaining('已核实生效'), findsOneWidget);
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

  testWidgets('并行步骤按编号更新，重置只清正文，工具完成后自动收起且回执保留', (tester) async {
    final service = await _ask(tester, '查课表与借阅');
    final emit = service.lastTools!.onTask;
    void step(int id, AiToolStepState state, [String? detail]) => emit(
      AiToolStep(
        stepId: BigInt.from(id),
        title: id == 1 ? '查询课表' : '查询借阅',
        summary: id == 1 ? '本周' : '全部借阅',
        state: state,
        detail: detail,
      ),
    );
    service.output.add('临时说明');
    step(1, AiToolStepState.running);
    step(2, AiToolStepState.running);
    await tester.pump();
    expect(find.text('本周'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.textContaining('正在查询课表'));
    await tester.pump();
    expect(find.byIcon(Icons.pending_outlined), findsNWidgets(2));
    expect(find.text('本周'), findsOneWidget);
    emit(const AiTextReset());
    step(2, AiToolStepState.failed, '暂不可用');
    await tester.pump();
    expect(find.textContaining('临时说明', findRichText: true), findsNothing);
    expect(find.byIcon(Icons.pending_outlined), findsOneWidget);
    expect(find.textContaining('暂不可用'), findsOneWidget);
    step(1, AiToolStepState.done, '共 3 门课');
    emit(AiTaskApproval('续借', '图书', (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('确认办理'), findsOneWidget);
    await tapChatText(tester, '不办理');
    for (final state in [
      AiLedgerState.failed,
      AiLedgerState.declined,
      AiLedgerState.uncertain,
    ]) {
      emit(
        AiLedgerReceipt(
          BigInt.from(state.index),
          'book',
          state.name,
          state,
          null,
        ),
      );
    }
    emit(const AiTaskFinished(stop: AiTaskStop.finished));
    await _end(tester, service);
    expect(find.textContaining('执行回执'), findsNWidgets(3));
    expect(find.text('执行回执 · 已取消办理'), findsOneWidget);
    expect(find.textContaining('共 3 门课'), findsNothing);
    await tester.ensureVisible(find.text('已调用 2 个工具（1 项失败）'));
    await tapChatText(tester, '已调用 2 个工具（1 项失败）');
    expect(find.textContaining('共 3 门课'), findsOneWidget);
    expect(find.textContaining('暂不可用'), findsOneWidget);
    expect(find.text('查询借阅'), findsOneWidget);
  });

  testWidgets('发新消息先撤下旧步骤并等待取消，旧事件和旧按钮均失效', (tester) async {
    final service = await _ask(tester, '续借一本书');
    final first = service.output;
    final gate = Completer<void>();
    first.onCancel = () => gate.future;
    final emit = service.lastTools!.onTask;
    final answers = <bool>[];
    service.lastTools!.onCard(_books('程序设计'));
    emit(AiTaskApproval('续借', '图书', answers.add));
    await tester.pumpAndSettle();
    final stale = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认办理'),
    );
    await askChat(tester, '只看课表');
    expect(first.hasListener, isFalse);
    expect(service.prompts, hasLength(1));
    expect(find.text('确认办理'), findsNothing);
    expect(find.text('已停止，未提交。'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    stale.onPressed!();
    emit(AiTaskApproval('旧操作', '图书', (_) => fail('不能续接旧步骤')));
    await tester.pump();
    expect(answers, isEmpty);
    expect(find.text('请确认旧操作'), findsNothing);
    expect(service.prompts, ['续借一本书', '只看课表']);
    await replyToChat(tester, service, '新回答');
  });

  testWidgets('预约已核实但待办未执行，后续失败不重发已提交操作', (tester) async {
    final service = await _ask(tester, '预约后建待办');
    final emit = service.lastTools!.onTask;
    emit(
      AiLedgerReceipt(
        BigInt.one,
        'book_or_cancel_space',
        '研讨室',
        AiLedgerState.succeeded,
        null,
      ),
    );
    emit(
      AiLedgerReceipt(
        BigInt.two,
        'manage_agenda',
        '创建待办',
        AiLedgerState.failed,
        null,
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.conflict));
    await _end(tester, service);
    expect(find.textContaining('已核实生效'), findsOneWidget);
    expect(find.text('执行回执 · 办理失败'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(find.text('编辑后重试'), findsNothing);
    expect(service.prompts, hasLength(1));
  });

  testWidgets('提交后断流只核对，不展示自动重发和改用临时对话', (tester) async {
    final service = await _ask(tester, '预约');
    final emit = service.lastTools!.onTask;
    emit(
      AiLedgerReceipt(
        BigInt.one,
        'book_or_cancel_space',
        '研讨室',
        AiLedgerState.uncertain,
        null,
      ),
    );
    emit(const AiTaskProgress(AiTaskPhase.checking));
    service.output.addError(const AiException('请重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('结果未知，请勿重复提交'), findsOneWidget);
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
    tools.onTask(auth);
    await tester.pumpAndSettle();
    await tapChatText(tester, '重新登录');
    expect(request, same(auth));
    tools.onCard(_books('换绑后的候选'));
    await mount(next);
    expect(first.output.hasListener, isTrue);
    tools.onBusiness!();
    tools.onTask(const AiTaskFinished(stop: AiTaskStop.finished));
    await _end(tester, first);
    expect(find.text('换绑后的候选'), findsOneWidget);
    expect(find.textContaining('本机办理结果'), findsNothing);
    expect(next.prompts, isEmpty);
  });
}
