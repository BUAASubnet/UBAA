part of 'task_offline.dart';

extension on _Turn {
  /// 只在模拟端已经收到指定请求后取消。放行后等实际处理完，再核对迟到结果。
  Future<void> stopInFlight(AiModelProfile profile) async {
    final server = d.stack.server;
    final booking = scenario.booking;
    final path = booking ? '/api/orders/88' : '/meta-local/opac/users/loans';
    server.holdPath(path);
    await start(profile);
    if (booking) await interact(profile);
    await until(() => server.hasPendingRequest(path));
    expect(server.hasPendingRequest(path), isTrue);
    expect(server.roomSubmitCount, booking ? 1 : 0);
    if (booking) {
      expect(approvals.single.kind, AiTaskAction.reserve);
      expect(receipts[0]?.status, AiTaskWriteStatus.possiblySent);
      expect(receipts[0]?.orderId, 88);
    }
    final sent = events.length;
    await d.tester.runAsync(subscription.cancel);
    server.releasePath(path);
    await pumpUntilReal(
      d.tester,
      () => booking ? campus.detailsServed == 1 : campus.loanList != null,
    );
    expect(await d.agenda(), isEmpty);
    expect(events, hasLength(sent));
    expect(server.renewAttempts, 0);
    expect(server.roomSubmitCount, booking ? 1 : 0);
    expect(
      events.whereType<AiTaskReceipt>().any(
        (r) => r.status == AiTaskWriteStatus.verified,
      ),
      isFalse,
    );
    scenario.checkRelay(null);
  }

  Future<void> switchAccount() async {
    await until(() => approvals.isNotEmpty);
    final stale = approvals.single;
    expect(stale.kind, AiTaskAction.renew);
    final tester = d.tester;
    await d.tap(find.byTooltip('设置'));
    await d.wait(find.textContaining('已占用'));
    await tester.scrollUntilVisible(
      find.text('退出登录'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await d.tap(find.text('退出登录'));
    final confirm = find.widgetWithText(FilledButton, '退出登录');
    if (confirm.evaluate().isNotEmpty) await d.tap(confirm);
    await d.wait(find.text('UBAA 登录'));
    await tester.enterText(
      find.byType(TextField).at(0),
      SimStudent.second.username,
    );
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await d.tap(find.widgetWithText(FilledButton, '登录'));
    await d.wait(find.byType(AssistantControls));
    final binding = (await tester.runAsync(d.stack.localAccountStore.read))!;
    expect(binding.account!.id == d.account, isFalse);
    expect(binding.account!.username == SimStudent.second.username, isTrue);
    await pumpUntilReal(tester, () => done, reason: '退出必须终止原订阅');
    final count = events.length;
    stale.respond(true);
    await tester.pump();
    expect(events, hasLength(count));
    expect(d.stack.server.renewAttempts, 0);
    expect(d.stack.server.roomSubmitCount, 0);
    expect(receipts.values.single.status, AiTaskWriteStatus.notExecuted);
    scenario.checkRelay(null);
  }

  Future<void> reauthenticate() async {
    final server = d.stack.server;
    await until(() => events.whereType<AiTaskAuthentication>().isNotEmpty);
    expect(done, isFalse, reason: '提交后的借阅核对要求重新认证');
    final event = events.whereType<AiTaskAuthentication>().single;
    expect(server.renewAttempts, 1);
    expect(receipts[0]?.status, AiTaskWriteStatus.possiblySent);
    final tester = d.tester;
    final prior = (await tester.runAsync(d.stack.localAccountStore.read))!;
    final entry = find.byType(AssistantEntry);
    final host = tester.widget<AssistantEntry>(entry);
    host.onTaskLogin!(tester.element(entry), event);
    await tester.pump();
    final password = find.byWidgetPredicate(
      (w) => w is TextField && w.obscureText,
    );
    await d.wait(password);
    await tester.enterText(password, 'fixture-password');
    await d.tap(find.widgetWithText(FilledButton, '登录'));
    final code = find.byKey(const ValueKey('captcha-answer-direct'));
    await d.wait(code);
    expect(campus.images, greaterThan(0));
    expect(campus.answers, 0);
    expect(server.renewAttempts, 1);
    await tester.enterText(code, 'a2b3c4');
    await d.tap(find.byKey(const ValueKey('captcha-submit')));
    await pumpUntilReal(tester, () => done, reason: '同号换代后仅恢复原书核对');
    final after = (await tester.runAsync(d.stack.localAccountStore.read))!;
    expect(after.account!.id == prior.account!.id, isTrue);
    expect(after.generation, greaterThan(prior.generation));
    expect(
      identical(tester.widget<AssistantEntry>(entry).service, d.assistant),
      isFalse,
    );
    expect(campus.answers, 1);
    expect(server.renewAttempts, 1);
    expect(approvals, hasLength(1));
  }

  /// 从正式聊天页发起，恢复历史后只刷新借阅列表，不再次执行续借。
  Future<void> renewInChat() async {
    final tester = d.tester;
    final server = d.stack.server;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('请确认续借'));
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('当前借阅 · 完整'), findsOneWidget);
        expect(
          find.textContaining('拓扑学导论\n应还 ${d.school.day(2)}'),
          findsOneWidget,
        );
        expect(server.renewAttempts, 0);
        await d.tap(find.widgetWithText(FilledButton, '确认续借'));
      },
    );
    expect(d.saved, isTrue);
    expect(d.savedAnswer == '已核实续借生效。', isTrue);
    expect(server.renewAttempts, 1);
    expect(find.text('续借回执 · 已核实续借生效'), findsOneWidget);
    expect(find.text('应还日：${d.school.day(16)}'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    final conversation = (await tester.runAsync(d.assistant.conversations))!
        .single;
    final history = (await tester.runAsync(
      () => d.assistant.messages(conversation.id),
    ))!;
    final cards = history.messages.last.cards;
    expect(
      cards.map((c) => c.kind),
      unorderedEquals([
        AiHistoryCardKind.exams,
        AiHistoryCardKind.loans,
        AiHistoryCardKind.renewed,
      ]),
    );
    expect(
      cards.expand((c) => c.rows).every((row) => row.reference == null),
      isTrue,
    );
    expect(
      cards
          .singleWhere((c) => c.kind == AiHistoryCardKind.loans)
          .rows
          .single
          .date,
      d.school.day(2),
    );
    expect(
      cards
          .singleWhere((c) => c.kind == AiHistoryCardKind.renewed)
          .rows
          .single
          .date,
      d.school.day(16),
    );
    await d.fresh();
    await d.tap(find.byTooltip('历史对话'));
    await d.tap(find.widgetWithText(ListTile, conversation.title));
    await d.wait(find.text('历史记录 · 续借回执'));
    expect(find.byTooltip('复制提问'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(find.text('确认续借'), findsNothing);
    final loans = find.ancestor(
      of: find.text('历史记录 · 当前借阅'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: loans, matching: find.text('去原页查看')),
      findsOneWidget,
    );
    campus.calls.clear();
    await d.tap(find.descendant(of: loans, matching: find.text('刷新')));
    await d.wait(find.text('刷新结果 · 当前借阅'));
    expect(
      find.textContaining('应还 ${d.school.day(16)} · 剩余续借 1 次'),
      findsOneWidget,
    );
    expect(endpoints.where((e) => e == TaskEndpoint.loans), hasLength(1));
    expect(server.renewAttempts, 1);
    expect(server.roomSubmitCount, 0);
    expect(await d.agenda(), isEmpty);
    final after = (await tester.runAsync(
      () => d.assistant.messages(conversation.id),
    ))!;
    expect(after.revision, history.revision);
    scenario.checkRelay(null);
  }
}
