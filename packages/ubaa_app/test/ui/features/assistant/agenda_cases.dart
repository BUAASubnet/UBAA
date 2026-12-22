part of 'chat_test.dart';

void _agendaTests() {
  testWidgets('清空过渡文字，模型回答不能覆盖多项回执，未知结果提示查询', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '续借两本书');
    service.output.add('正在查看图书');
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('正在查看图书', findRichText: true), findsWidgets);
    final send = service.lastTools!.onTask;
    send(const AiTextReset());
    send(
      AiLedgerReceipt(
        1,
        'renew_library_loans',
        '数学',
        AiLedgerState.uncertain,
        null,
      ),
    );
    send(
      AiLedgerReceipt(
        2,
        'renew_library_loans',
        '英语',
        AiLedgerState.failed,
        null,
      ),
    );
    send(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        historySaved: true,
        hasMessage: true,
      ),
    );
    await _reply(tester, service, '已经全部办好');
    expect(find.textContaining('正在查看图书', findRichText: true), findsNothing);
    expect(find.textContaining('结果未知，请勿重复提交'), findsOneWidget);
    expect(find.text('执行回执 · 办理失败'), findsOneWidget);
    expect(find.textContaining('本轮未办理业务'), findsNothing);
    expect(find.text('只读核对'), findsNothing);
    expect(find.textContaining('可前往原页或通过查询确认'), findsOneWidget);
    expect(service.prompts, hasLength(1));
  });
  testWidgets('结构化待办与多项日程单卡默认全选、支持勾选微调且屏蔽中间读卡片', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '记一下，下周一之前要交开源导论的作业');
    final tools = service.lastTools!;
    tools.onTask(
      const AiToolStep(
        stepId: 1,
        title: '查询课程',
        summary: '开源',
        state: AiToolStepState.done,
      ),
    );
    tools.onTask(
      AiReadCard((
        kind: AiHistoryCardKind.academic,
        fetchedAtMs: DateTime.utc(2026, 12, 22, 5, 0).millisecondsSinceEpoch,
        rows: const [
          (
            title: '开源软件开发导论',
            subtitle: '李老师',
            badge: null,
            recording: null,
            reference: null,
            date: null,
            start: null,
            end: null,
            notArranged: false,
            remaining: null,
            available: null,
            restriction: null,
          ),
        ],
        coverage: AiTaskCoverage.complete,
        linked: false,
      )),
    );
    AiApprovalDecision? decided;
    tools.onTask(
      AiTaskApproval.structured(
        operation: '新建待办',
        accept: '添加待办',
        reject: '取消',
        items: const [
          AiApprovalItem(
            target: '交开源导论作业 · 2026-12-29 00:00 截止',
            consequence: '创建待办',
            tool: 'manage_agenda',
            isLocal: true,
            agenda: AiAgendaProposal(
              action: 'create',
              isTask: true,
              title: '交开源导论作业',
              start: '2026-12-29T00:00:00',
              courseName: '开源软件开发导论',
            ),
          ),
        ],
        respondDecision: (value) => decided = value,
      ),
    );
    await tester.pumpAndSettle();
    // 写入轮次主屏不展示课程读卡片大卡（仅在过程折叠栏中查看）
    expect(find.text('课程信息'), findsNothing);
    // 单条待办不出现复选框，显示课程标签与人类可读截止时间（无原始 ISO 串）
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('待办'), findsOneWidget);
    expect(find.text('开源软件开发导论'), findsOneWidget);
    expect(find.textContaining('2026-12-29T'), findsNothing);
    expect(find.textContaining('24:00'), findsOneWidget);
    // 就地微调标题，无需重跑模型
    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '交开源导论作业'),
      '交开源导论大作业',
    );
    await tester.tap(find.text('应用修改'));
    await tester.pumpAndSettle();
    expect(find.text('交开源导论大作业'), findsOneWidget);
    // 点一次“添加待办”直接提交，无二次确认卡
    await tester.tap(find.text('添加待办'));
    await tester.pump();
    expect(decided?.approved, isTrue);
    expect(decided?.edits.single.title, '交开源导论大作业');
    tools.onTask(
      const AiLedgerReceipt(
        1,
        'manage_agenda',
        '交开源导论大作业 · 12-28 24:00 截止',
        AiLedgerState.succeeded,
        null,
        agendaId: 'agenda-1',
      ),
    );
    tools.onTask(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        historySaved: true,
        hasMessage: true,
      ),
    );
    await _reply(tester, service, '已为你添加待办。');
    // 原位收拢为紧凑成功条，不残留待确认按钮
    expect(find.text('添加待办'), findsNothing);
    expect(find.textContaining('已核实生效'), findsOneWidget);
    expect(find.textContaining('交开源导论大作业'), findsOneWidget);
  });
  testWidgets('普通对话展示实际前后时间，拒绝后显示本机回执，切换临时会话隔离目标', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '把刚才的复习推迟一小时');
    final first = service.lastTools!.agenda!;
    bool? answer;
    final old = service.lastTools!;
    old.onTask(
      AiTaskApproval(
        '修改日程',
        '复习 14:00 至 15:00 → 复习 15:00 至 16:00',
        (value) => answer = value,
        reject: '拒绝',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('14:00'), findsOneWidget);
    expect(find.textContaining('16:00'), findsOneWidget);
    await tester.tap(find.text('拒绝'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(answer, isFalse);
    old.onTask(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        localStatus: AiTaskLocalStatus.declined,
        historySaved: true,
      ),
    );
    await _reply(tester, service, '已拒绝修改日程「复习」，未执行。');
    expect(find.textContaining('已拒绝修改日程', findRichText: true), findsOneWidget);
    await _ask(tester, '取消刚才');
    final second = service.lastTools!.agenda!;
    expect(second.session, same(first.session));
    expect(second.number, greaterThan(first.number));
    await _reply(tester, service, '没有目标');
    await _press(tester, '新会话');
    await _ask(tester, '取消刚才');
    expect(service.lastTools!.agenda!.session, isNot(same(first.session)));
    old.onTask(
      AiTaskApproval('删除日程', '复习', (_) => fail('旧轮不能提交'), accept: '确认删除'),
    );
    await tester.pump();
    expect(find.text('确认删除'), findsNothing);
    await _reply(tester, service, '无');
  });
}
