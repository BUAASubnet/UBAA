import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';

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
  testWidgets('空对话不提示用户输入什么，普通查询请求只展示文本回复不弹查询卡片', (tester) async {
    final service = ChatTestService()..items = [primaryProfile];
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    expect(find.text('有什么想问的？'), findsNothing);
    expect(find.text('下一场考试前会到期的书还有几本？'), findsNothing);
    expect(find.text('查明天的课表和考试'), findsNothing);
    expect(tester.widget<TextField>(chatInput).decoration?.hintText, '输入问题…');
    await askChat(tester, '明天有什么课？');
    service.lastTools!.onTask(
      AiReadCard((
        kind: AiHistoryCardKind.schedule,
        fetchedAtMs: 123,
        linked: false,
        coverage: AiTaskCoverage.complete,
        rows: const [
          (
            title: '高等数学',
            reference: null,
            date: '2026-12-23',
            start: null,
            end: null,
            subtitle: '主楼 101',
            badge: null,
            notArranged: false,
            remaining: null,
            available: null,
            restriction: null,
            recording: null,
          ),
        ],
      )),
    );
    await replyToChat(tester, service, '明天上午 8:00 有高等数学（主楼 101）。');
    expect(
      find.textContaining('明天上午 8:00 有高等数学', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('去原页查看'), findsNothing);
    expect(find.text('课表'), findsNothing);
  });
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
        1,
        'library_renew',
        '编译原理',
        AiLedgerState.uncertain,
        null,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('结果未知'), findsWidgets);
    emit(
      AiLedgerReceipt(
        1,
        'library_renew',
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
    await tester.tap(find.textContaining('本轮详情'));
    await tester.pumpAndSettle();
    expect(find.textContaining('模型请求 2 次 · 工具调用 3 次'), findsOneWidget);
    expect(find.textContaining('输入 42 Token'), findsOneWidget);
    expect(find.textContaining('输出 0 Token'), findsNothing);
    expect(service.prompts, hasLength(1));
  });

  testWidgets('并行步骤与思考合并至统一过程条，重置只清正文，工具完成后自动收起且回执保留', (tester) async {
    final service = await _ask(tester, '查课表与借阅');
    final emit = service.lastTools!.onTask;
    void step(int id, AiToolStepState state, [String? detail]) => emit(
      AiToolStep(
        stepId: id,
        title: id == 1 ? '查询课表' : '查询借阅',
        summary: id == 1 ? '本周' : '全部借阅',
        state: state,
        detail: detail,
      ),
    );
    emit(const AiReasoningDelta('先核对本周课表与借阅'));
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
    expect(find.textContaining('先核对本周课表与借阅'), findsOneWidget);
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
    await tester.tap(find.text('不办理'));
    await tester.pump();
    for (final state in [
      AiLedgerState.failed,
      AiLedgerState.declined,
      AiLedgerState.uncertain,
    ]) {
      emit(AiLedgerReceipt(state.index, 'book', state.name, state, null));
    }
    emit(const AiTaskFinished(stop: AiTaskStop.finished));
    await _end(tester, service);
    expect(find.textContaining('执行回执'), findsNWidgets(3));
    expect(find.text('执行回执 · 已取消办理'), findsOneWidget);
    expect(find.textContaining('共 3 门课'), findsNothing);
    final traceHeader = find.textContaining('已调用 2 个工具（1 项失败）');
    await tester.ensureVisible(traceHeader);
    await tester.tap(traceHeader);
    await tester.pumpAndSettle();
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
        1,
        'spaces_book_or_cancel',
        '研讨室',
        AiLedgerState.succeeded,
        null,
      ),
    );
    emit(
      AiLedgerReceipt(2, 'agenda_manage', '创建待办', AiLedgerState.failed, null),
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
        1,
        'spaces_book_or_cancel',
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
            child: Scaffold(
              body: Builder(
                builder: (context) =>
                    AssistantEntry.headerButton(context) ??
                    const SizedBox.shrink(),
              ),
            ),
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

  testWidgets('ask_user 等待态在底部输入框发送直接作答，不顶掉当前轮次', (tester) async {
    final service = await _ask(tester, '查空教室');
    final emit = service.lastTools!.onTask;
    String? answered;
    emit(
      AiTaskQuestion(
        question: '在哪个校区？',
        options: const ['沙河', '学院路'],
        allowCustom: true,
        respond: (value) => answered = value,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('在哪个校区？'), findsOneWidget);

    await tester.enterText(find.byType(TextField).last, '沙河主楼');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(answered, '沙河主楼');
    expect(service.prompts, ['查空教室']);
    expect(find.text('在哪个校区？'), findsNothing);
    await replyToChat(tester, service, '已查询沙河主楼空教室');
  });

  testWidgets('先失败后成功时回执显示动作名并弱化前置失败，不弱化结果未知', (tester) async {
    final service = await _ask(tester, '建文件夹并分享');
    final emit = service.lastTools!.onTask;
    emit(
      const AiLedgerReceipt(
        1,
        'files_manage_drive',
        '个人云盘 / 编译实验报告',
        AiLedgerState.failed,
        '云盘拒绝操作，请检查目标、同名文件与输入',
        actionLabel: '新建文件夹',
      ),
    );
    emit(
      const AiLedgerReceipt(
        2,
        'files_manage_share',
        '编译实验报告',
        AiLedgerState.succeeded,
        null,
        actionLabel: '创建分享',
      ),
    );
    await replyToChat(tester, service, '已生成分享链接');
    expect(find.text('办理失败 · 新建文件夹'), findsOneWidget);
    expect(find.text('执行回执 · 办理失败 · 新建文件夹'), findsNothing);
    expect(find.text('云盘拒绝操作，请检查目标、同名文件与输入'), findsOneWidget);
    expect(find.text('已核实生效 · 创建分享'), findsOneWidget);
  });

  testWidgets('反向列表中展开与收起过程条时标题栏锚定原位且可由底部收起', (tester) async {
    final service = await _ask(tester, '检查过程条锚定');
    final emit = service.lastTools!.onTask;
    emit(
      AiReasoningDelta(
        List.filled(6, '这是一段较长的思考过程，用于验证展开时标题栏不会向上飞出屏幕顶部。').join('\n'),
      ),
    );
    emit(
      const AiToolStep(
        stepId: 1,
        title: '读取网页',
        summary: 'example.edu.cn',
        state: AiToolStepState.done,
        detail: '已完成',
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.finished));
    await replyToChat(
      tester,
      service,
      List.filled(18, '这是用于撑开列表高度的回复正文段落，确保聊天列表处于可滚动状态。').join('\n\n'),
    );

    final list = find.byType(ListView);
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: list, matching: find.byType(Scrollable)),
    );
    scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
    await tester.pumpAndSettle();

    final header = find.textContaining('已思考 · 读取网页');
    expect(header, findsOneWidget);
    final beforeY = tester.getTopLeft(header).dy;

    await tester.tap(header);
    await tester.pumpAndSettle();
    final expandedY = tester.getTopLeft(header).dy;
    expect((expandedY - beforeY).abs(), lessThan(2.0));
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsNothing);
    final collapsedY = tester.getTopLeft(header).dy;
    expect((collapsedY - beforeY).abs(), lessThan(2.0));
  });
}
