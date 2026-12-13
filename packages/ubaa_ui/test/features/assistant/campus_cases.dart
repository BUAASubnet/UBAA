part of 'chat_test.dart';

void _campusTests() {
  testWidgets('仅展示资料的许可不能代替本次分析授权，拒绝后旧按钮失效', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '看一下博雅课中有没有高阶导数');
    final tools = service.lastTools!;
    final replies = <AiTaskPermissionChoice>[];
    tools.onTask!(
      AiTaskPermission(AiDataCategory.boya, replies.add, summaryOnly: true),
    );
    await tester.pump();
    expect(find.text('始终允许'), findsNothing);
    expect(find.textContaining('不发送清单内容'), findsOneWidget);
    final stale = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '仅本次'))
        .onPressed!;
    await _tapText(tester, '不允许');
    stale();
    expect(replies, [AiTaskPermissionChoice.deny]);
    tools.onTask!(const AiTaskFinished(stop: AiTaskStop.denied));
    await _reply(tester, service, '');
  });
  testWidgets('普通对话可逐次选择引用记忆，临时对话不装载个人记忆', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '参考我的复习笔记');
    expect(service.lastTools!.onTask, isNotNull);
    final emit = service.lastTools!.onTask!;
    int? index;
    emit(
      AiTaskOptions(
        const AiBusinessSelection('选择一条记忆', [
          '复习 · 春季',
          '复习 · 秋季',
        ], submit: false),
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
    expect(service.lastTools!.onTask, isNotNull);
    expect(service.prompts, ['参考我的复习笔记', '临时提问']);
    await _reply(tester, service, '回答');
  });
}
