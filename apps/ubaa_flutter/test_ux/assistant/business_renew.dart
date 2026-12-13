part of 'business.dart';

const _verified = '续借回执 · 已核实续借生效';

extension on ChatDriver {
  Future<void> verifyOnce() async {
    final data = await onlyHistory();
    expect(data.row.title, '本次分析');
    expect(data.history.messages.map((m) => m.text), [
      '本次分析',
      '已结束本次分析，未保留明细。',
    ]);
    expect(data.history.messages.expand((m) => m.cards), isEmpty);
  }

  // 旧版全部权限不能代替类别授权或免确认。每次仅同意本轮读借阅。
  Future<void> renewTask({bool? accept, String? fault, String? hold}) async {
    final old = (await tester.runAsync(assistant.profiles))!.single;
    expect(old.allows(AiDataCategory.loans), isFalse);
    expect(old.automaticRenewal, isFalse);
    final mock = File('$metrics/mock_fault');
    if (fault != null) mock.writeAsStringSync(fault);
    final attempts = server.loanAttempts;
    try {
      await ask(
        _renew,
        afterSend: () async {
          await wait(find.text('允许使用图书借阅？'));
          expect(server.loanAttempts, attempts);
          await tap(find.text('仅本次'));
          if (hold != null) {
            await pumpUntilReal(tester, () => server.hasPendingRequest(hold));
            await tap(find.byTooltip('停止生成'));
          } else if (accept != null) {
            await wait(find.text('请确认续借'));
            expect(
              find.textContaining('拓扑学导论\n应还 ${school.day(2)}'),
              findsOneWidget,
            );
            expect(server.renewAttempts, 0);
            await tap(find.text(accept ? '确认续借' : '不办理'));
          }
        },
      );
    } finally {
      if (fault != null) mock.deleteSync();
      if (hold != null) server.releasePath(hold);
    }
    expect(calls, [
      'query_loans',
      if (accept != null || fault == 'duplicate') 'propose_school_action',
      if (fault == 'duplicate') 'propose_school_action',
    ]);
    if (accept != null || fault == 'duplicate') {
      expect(requests.last['results'], 1);
    }
    expect(dialogs, isEmpty);
    expect(failures, isEmpty);
    final current = (await tester.runAsync(assistant.profiles))!.single;
    expect(current.allows(AiDataCategory.loans), isFalse);
    expect(current.automaticRenewal, isFalse);
    expect(await agenda(), isEmpty);
  }
}

void _renewalTests() {
  testWidgets('逐条确认中拒绝续借，未写入也未显示成功', (tester) async {
    final d = await _open(tester, full: false);
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    await d.renewTask(accept: false);
    expect(d.has('续借回执 · 未执行'), isTrue);
    expect(d.has('已取消后续步骤。'), isTrue);
    expect(d.has(_verified), isFalse);
    // 取消任务不保存未完成的提问、答复或借阅来源卡。
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });

  testWidgets('独立单笔在确认框拒绝续借，保留未提交回执且不新增历史', (tester) async {
    final d = await _open(tester, full: false);
    await d.ask(_renew, standalone: true, action: '拒绝续借');
    d.verifyAction('loan_renew', standalone: true);
    expect(d.dialogs, {'拒绝续借'});
    expect(d.phase('已拒绝'), isTrue);
    expect(d.phase('办理成功'), isFalse);
    expect(d.receipt, contains('未提交'));
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });

  testWidgets('独立办理续借回执未知：展示只读核对结果，不重放也不误报成功', (tester) async {
    final d = await _open(tester);
    d.server.fault = SimFault.unknown;
    await d.ask(_renew, standalone: true);
    d.verifyAction('loan_renew', standalone: true);
    expect(d.dialogs, isEmpty);
    expect(d.server.renewAttempts, 1);
    expect(d.school.postRenewReads, greaterThan(0));
    expect(d.phase('结果待核对，请勿重复提交'), isTrue);
    expect(d.phase('办理成功'), isFalse);
    expect(d.receipt, contains('最新状态：'));
    expect(d.receipt, contains('续借次数：2'));
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    final latest = await d.loan();
    expect(latest.renewTimes, 2);
    expect(latest.dueDate, startsWith(d.school.day(16)));
    expect(d.server.renewAttempts, 1);
  });

  for (final lost in [true, false]) {
    testWidgets('续借已落库但回执未知：只读核对、不重放，核对失败=$lost', (tester) async {
      final d = await _open(tester);
      final task = SimTaskCampus()..failRenewalCheck = lost;
      d.school.task = task;
      d.server.fault = SimFault.unknown;
      await d.renewTask(accept: true);
      expect(d.server.renewAttempts, 1);
      expect(d.school.postRenewReads, greaterThan(0));
      expect(d.has(_verified), !lost);
      expect(d.has('结果待核对，请勿重复提交。'), lost);
      if (lost) {
        expect(d.has('续借回执 · 可能已提交，待核对'), isTrue);
        expect(find.byTooltip('重新提问'), findsNothing);
        await d.verifyOnce();
      } else {
        expect(d.has('应还日：${d.school.day(16)}'), isTrue);
        await d.verifyOnce();
      }
      task.failRenewalCheck = false;
      final latest = await d.loan();
      expect(latest.renewTimes, 2);
      expect(latest.dueDate, startsWith(d.school.day(16)));
      expect(d.server.renewAttempts, 1);
    });
  }

  testWidgets('同轮重复的写提议不能触发两次提交，停止后晚到的读取也不能提交', (tester) async {
    final d = await _open(tester);
    await d.renewTask(fault: 'duplicate');
    expect(d.has('操作内容不完整，已停止后续步骤。'), isTrue);
    expect(d.server.renewAttempts, 0);
    expect(d.has(_verified), isFalse);
    await d.fresh();
    const path = '/meta-local/opac/users/loans';
    d.server.holdPath(path);
    final reads = d.school.loanReads;
    await d.renewTask(hold: path);
    await pumpUntilReal(tester, () => d.school.loanReads > reads);
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
    expect(d.has('确认续借'), isFalse);
    expect(d.has(_verified), isFalse);
  });

  testWidgets('模型夹带虚假成功而学校离线时，只显示真实的未办理状态', (tester) async {
    final d = await _open(tester);
    final reads = d.server.loanAttempts;
    d.server.fault = SimFault.offline;
    await d.renewTask(fault: 'false_success');
    expect(d.requests.first['first'], isNotNull);
    expect(d.server.loanAttempts, greaterThan(reads));
    expect(d.has('当前借阅 · 未能读取'), isTrue);
    expect(d.has('资料不完整，已停止后续步骤。'), isTrue);
    await d.verifyOnce();
    expect(d.has(_verified), isFalse);
    expect(find.textContaining('已成功续借图书', findRichText: true), findsNothing);
    d.server.fault = SimFault.none;
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });
}
