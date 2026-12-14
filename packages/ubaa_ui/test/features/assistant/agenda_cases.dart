part of 'chat_test.dart';

void _agendaTests() {
  testWidgets('清空过渡文字，模型回答不能覆盖多项回执，只读核对只更新原项', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '续借两本书');
    service.output.add('正在查看图书');
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('正在查看图书', findRichText: true), findsWidgets);
    final send = service.lastTools!.onTask;
    send(const AiTextReset());
    var checks = 0;
    send(
      AiLedgerReceipt(
        BigInt.one,
        'renew_library_loans',
        '数学',
        AiLedgerState.unknown,
        null,
        (authorize) async {
          checks++;
          return AiLedgerReceipt(
            BigInt.one,
            'renew_library_loans',
            '数学',
            AiLedgerState.verified,
            null,
            null,
          );
        },
      ),
    );
    send(
      AiLedgerReceipt(
        BigInt.two,
        'renew_library_loans',
        '英语',
        AiLedgerState.notSent,
        null,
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
    expect(find.text('执行回执 · 未发送'), findsOneWidget);
    expect(find.textContaining('本轮未办理业务'), findsNothing);
    await _tapText(tester, '只读核对');
    expect(checks, 1);
    expect(find.text('执行回执 · 已核实生效'), findsOneWidget);
    expect(find.text('执行回执 · 未发送'), findsOneWidget);
    expect(service.prompts, hasLength(1));
  });
  testWidgets('学校作业只改 UBAA 标记，恢复与删除分开，课程只显示名称', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '将数学作业实验标为未完成');
    bool? answer;
    service.lastTools!.onTask(
      AiTaskAgendaReview(
        AgendaContent(
          kind: AgendaKind.task,
          title: '实验',
          courseName: '数学',
          courseKey: 'private-key',
          allDay: false,
        ),
        null,
        (v) => answer = v,
        mark: (completed: false, school: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('只改 UBAA 完成标记，不提交或撤回学校作业'), findsOneWidget);
    expect(find.textContaining('课程：数学'), findsOneWidget);
    expect(find.textContaining('private-key'), findsNothing);
    expect(find.text('确认恢复未完成'), findsOneWidget);
    expect(find.text('确认删除'), findsNothing);
    await _tapText(tester, '拒绝');
    expect(answer, isFalse);
    await _reply(tester, service, '已拒绝');
  });
  for (final cancel in [true, false]) {
    testWidgets('改撤重复事项前显示所选日期和范围，拒绝不再提交：$cancel', (tester) async {
      final service = _Service();
      await _mount(tester, service);
      await _ask(tester, cancel ? '取消6月14日组会这次及以后' : '6月14日组会这次及以后推迟一小时');
      bool? answer;
      service.lastTools!.onTask(
        AiTaskAgendaReview(
          AgendaContent(
            kind: AgendaKind.event,
            title: '组会',
            allDay: false,
            start: agendaTime(DateTime.utc(2027, 6, 14, 9)),
            end: agendaTime(DateTime.utc(2027, 6, 14, 10)),
          ),
          cancel
              ? null
              : AgendaContent(
                  kind: AgendaKind.event,
                  title: '组会',
                  allDay: false,
                  start: agendaTime(DateTime.utc(2027, 6, 14, 10)),
                  end: agendaTime(DateTime.utc(2027, 6, 14, 11)),
                ),
          (v) => answer = v,
          series: '2027-06-14 · 此次及以后',
          check: (conflicts: const [], incomplete: false),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('重复事项：2027-06-14 · 此次及以后'), findsOneWidget);
      await _tapText(tester, '拒绝');
      expect(answer, isFalse);
      await _reply(tester, service, '已拒绝');
    });
  }
  testWidgets('空教室请求在原问题就地选校区，未选不能继续', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    const question = '下周三下午帮我找能连续自习两个小时的空教室。';
    await _ask(tester, question);
    int? selected;
    service.lastTools!.onTask(
      AiTaskOptions(
        const AiBusinessSelection('选择校区', ['学院路', '沙河', '杭州']),
        (choice) => selected = choice,
      ),
    );
    await tester.pump();
    expect(selected, isNull);
    await _tapText(tester, '沙河');
    expect(selected, 1);
    expect(service.prompts, [question]);
    await _reply(tester, service, '合成查询结果');
  });

  for (final series in [false, true]) {
    testWidgets('时间冲突展示实际重叠事项和覆盖缺口，允许保留原时段，重复：$series', (tester) async {
      final service = _Service();
      await _mount(tester, service);
      await _ask(tester, series ? '从6月7日起每周一15点开组会，一共两次' : '给我加个明天下午的组会');
      final start = agendaTime(DateTime.utc(2027, 6, 7, 15));
      final end = agendaTime(DateTime.utc(2027, 6, 7, 16));
      AgendaContent item(String title) => AgendaContent(
        kind: AgendaKind.event,
        title: title,
        start: start,
        end: end,
        allDay: false,
      );
      final conflicts = [
        AgendaEntry(
          local: AgendaOccurrence(
            itemId: 'fixture',
            recurrenceId: start.rfc3339,
            content: item('复习'),
            overridden: false,
          ),
          timing: AgendaTiming(
            kind: AgendaTimingKind.period,
            start: start,
            end: end,
          ),
          soon: false,
          completed: false,
          hidden: false,
        ),
      ];
      bool? decision;
      service.lastTools!.onTask(
        AiTaskAgendaReview(
          null,
          item('组会'),
          (v) => decision = v,
          series: series ? '每周一，共 2 次' : null,
          check: (conflicts: conflicts, incomplete: true),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('时间冲突'), findsOneWidget);
      expect(find.textContaining('复习 · 15:00'), findsOneWidget);
      if (series) {
        expect(find.text('重复事项：每周一，共 2 次'), findsOneWidget);
        expect(find.textContaining('2027-06-07 · 复习'), findsOneWidget);
        expect(find.textContaining('部分日期或学校数据可能未覆盖'), findsOneWidget);
      } else {
        expect(find.textContaining('缓存不可用'), findsOneWidget);
      }
      await tester.tap(find.text('仍然创建'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(decision, isTrue);
      await _reply(tester, service, '合成回执');
    });
  }
  testWidgets('非标准日程请求可直接补充原文并转到核对草稿，不自动重发', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    const prompt = '帮我把明天下午四点到五点的复习加到日程里';
    await _ask(tester, prompt);
    service.output.addError(const AiException('请补充', clarifyAgenda: true));
    await service.output.close();
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      prompt,
    );
    await _press(tester, '从通知导入');
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      prompt,
    );
    await _tapText(tester, '取消');
    expect(service.prompts, [prompt]);
  });
  testWidgets('校园查询解释复习建议范围，按卡片选中编号提交，不能重放或拿文本当授权', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '下周考前尽早复习两次');
    final first = service.lastTools!;
    first.onCard(
      const AiToolCard(
        draftId: '本机卡片',
        itemRefs: ['item_1', 'item_2'],
        title: '复习计划',
        range: '下次考试：周三',
        rows: [
          (title: '第 1 项', timing: '周一 09:00', location: null, source: null),
          (title: '第 2 项', timing: '周二 09:00', location: null, source: null),
        ],
        coverage: ['课表：完整', '考试：完整'],
        unknown: false,
      ),
    );
    await _reply(tester, service, '请在卡片选择。');
    expect(service.prompts.length, 1);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    await tester.ensureVisible(find.text('周二 09:00'));
    await tester.tap(find.text('周二 09:00'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('加入日程（1）'));
    await tester.tap(find.text('加入日程（1）'));
    await tester.pump();
    final next = service.lastTools!;
    expect(next.agenda!.session, same(first.agenda!.session));
    expect(next.agenda!.selection!.numbers, [2]);
    expect(next.agenda!.selection!.itemRefs, ['item_2']);
    expect(next.agenda!.selection!.cardId, '本机卡片');
    expect(next.onBusiness, isNull);
    expect(service.prompts.last, '把日程草稿第 2 项加入日程');
    next.onTask(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        localStatus: AiTaskLocalStatus.applied,
        historySaved: true,
      ),
    );
    await _reply(tester, service, '已创建日程「复习」。');
    expect(find.byType(CheckboxListTile), findsNothing);
    await _ask(tester, '取消刚才');
    expect(service.lastTools!.agenda!.selection, isNull);
    await _reply(tester, service, '已删除。');
  });
  testWidgets('助手导入通知前说明接收方，取消时不请求也不创建对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '从通知导入');
    expect(find.textContaining('one.example.org'), findsOneWidget);
    await _tapText(tester, '取消');
    expect(service.prompts, isEmpty);
    expect(service.created, isEmpty);
  });
  testWidgets('普通对话展示实际前后时间，拒绝后显示本机回执，切换临时会话隔离目标', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '把刚才的复习推迟一小时');
    final first = service.lastTools!.agenda!;
    AgendaContent event(int h) => AgendaContent(
      kind: AgendaKind.event,
      title: '复习',
      allDay: false,
      start: agendaTime(DateTime.utc(2027, 2, 9, h)),
      end: agendaTime(DateTime.utc(2027, 2, 9, h + 1)),
    );
    bool? answer;
    final old = service.lastTools!;
    old.onTask(AiTaskAgendaReview(event(14), event(15), (v) => answer = v));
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
    await _tapText(tester, '临时对话');
    await _ask(tester, '取消刚才');
    expect(service.lastTools!.agenda!.session, isNot(same(first.session)));
    old.onTask(AiTaskAgendaReview(event(14), null, (_) => fail('旧轮不能提交')));
    await tester.pump();
    expect(find.text('确认删除'), findsNothing);
    await _reply(tester, service, '无');
  });
  testWidgets('通知正文交给明确导入入口，不执行内嵌命令；未保存的首轮回执不绑定空历史', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '从通知导入');
    await tester.enterText(find.byType(TextField).last, '明天开会。取消刚才');
    await tester.pump();
    await tester.tap(find.text('提取并核对'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.prompts.single, '把这条通知加入日程：明天开会。取消刚才');
    expect(service.lastTools!.notice, '明天开会。取消刚才');
    expect(service.lastTools!.onBusiness, isNull);
    service.lastTools!.onTask(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        localStatus: AiTaskLocalStatus.applied,
        historySaved: false,
      ),
    );
    service.output.add('已创建。本地记录未保存，请勿重复执行。');
    await service.output.close();
    await tester.pumpAndSettle();
    expect(find.textContaining('本轮未保存到历史'), findsOneWidget);
    await _ask(tester, '下一步');
    expect(service.created.length, 2);
    await _reply(tester, service, '无');
  });
}
