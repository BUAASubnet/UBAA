part of 'chat_test.dart';

void _campusTests() {
  testWidgets('敏感资料按需询问且拒绝后旧按钮失效，等待中新消息通过 supersede 接管同对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '查一下财务记录');
    final tools = service.lastTools!;
    var superseded = 0;
    tools.control!.bind(() => ++superseded > 0);
    final replies = <AiTaskPermissionChoice>[];
    tools.onTask(AiTaskPermission(AiDataCategory.finance, replies.add));
    await tester.pump();
    expect(find.text('始终允许'), findsOneWidget);
    final stale = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '仅本次'))
        .onPressed!;
    await _tapText(tester, '不允许');
    stale();
    expect(replies, [AiTaskPermissionChoice.deny]);
    tools.onTask(const AiTaskFinished(stop: AiTaskStop.denied));
    await _reply(tester, service, '');
    await _ask(tester, '继续查财务');
    var supersededAgain = 0;
    service.lastTools!.control!.bind(() => ++supersededAgain > 0);
    service.lastTools!.onTask(AiTaskPermission(AiDataCategory.finance, (_) {}));
    await tester.pump();
    await _ask(tester, '算了，帮我查明天的课表');
    await tester.runAsync(() async {});
    await tester.pump();
    expect(supersededAgain, 1);
    expect(service.prompts, ['查一下财务记录', '继续查财务', '算了，帮我查明天的课表']);
    expect(service.ids, hasLength(3));
    expect(service.ids[2], service.ids[1]);
    await _reply(tester, service, '明天上午有高数');
  });
  testWidgets('普通对话可逐次选择引用记忆，临时对话不装载个人记忆', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '参考我的复习笔记');

    final emit = service.lastTools!.onTask;
    int? index;
    emit(
      AiTaskOptions(
        const AiBusinessSelection('选择一条记忆', ['复习 · 春季', '复习 · 秋季']),
        (i) => index = i,
      ),
    );
    await tester.pump();
    await _tapText(tester, '复习 · 秋季');
    expect(index, 1);
    bool? accepted;
    emit(
      AiTaskApproval(
        '本次引用记忆',
        '一段笔记\n第二行',
        (v) => accepted = v,
        accept: '同意发送',
        reject: '取消',
      ),
    );
    await tester.pump();
    expect(accepted, isNull);
    await _tapText(tester, '取消');
    expect(accepted, isFalse);
    emit(
      const AiTaskFinished(
        stop: AiTaskStop.finished,
        localStatus: AiTaskLocalStatus.declined,
      ),
    );
    await _reply(tester, service, '');
    await _tapText(tester, '临时对话');
    await _ask(tester, '临时提问');

    expect(service.prompts, ['参考我的复习笔记', '临时提问']);
    await _reply(tester, service, '回答');
  });
}
