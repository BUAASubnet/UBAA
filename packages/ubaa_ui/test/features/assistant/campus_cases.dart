part of 'chat_test.dart';

void _campusTests() {
  testWidgets('拒绝办理后旧按钮失效，等待中新消息通过 supersede 接管同对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '查一下财务记录');
    final tools = service.lastTools!;
    var superseded = 0;
    tools.control!.bind(() => ++superseded > 0);
    final replies = <bool>[];
    tools.onTask(AiTaskApproval('办理', '目标', replies.add));
    await tester.pump();
    final stale = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '确认办理'))
        .onPressed!;
    await _tapText(tester, '不办理');
    stale();
    expect(replies, [false]);
    tools.onTask(AiTaskApproval('再次办理', '目标', replies.add));
    await tester.pump();
    await _ask(tester, '算了，帮我查明天的课表');
    await tester.runAsync(() async {});
    await tester.pump();
    expect(superseded, 1);
    expect(service.prompts, ['查一下财务记录', '算了，帮我查明天的课表']);
    expect(service.ids, hasLength(2));
    expect(service.ids[0], service.ids[1]);
    await _reply(tester, service, '明天上午有高数');
  });
  testWidgets('选择记忆后取消修改，临时对话可另行提问', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '修改我的复习笔记');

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
        '修改记忆',
        '一段笔记\n第二行',
        (v) => accepted = v,
        accept: '保存修改',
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

    expect(service.prompts, ['修改我的复习笔记', '临时提问']);
    await _reply(tester, service, '回答');
  });
}
