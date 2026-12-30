part of 'chat_test.dart';

void _experienceTests() {
  testWidgets('仅本轮真实工具事件能更新进度，停止后不接收旧回执', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '帮我看看');
    final send = service.lastTools!.onEvent!;
    send(AiActivity.appAction, AiPhase.started);
    await tester.pump();
    expect(find.textContaining('本机操作：执行中'), findsOneWidget);
    send(AiActivity.appAction, AiPhase.completed);
    await _reply(tester, service, '已经记住了');
    expect(find.textContaining('本机操作：调用结束'), findsOneWidget);
    expect(find.textContaining('本机操作：保存成功'), findsNothing);
    await _ask(tester, '另一轮');
    final next = service.lastTools!.onEvent!;
    next(AiActivity.appAction, AiPhase.submitting);
    await tester.pump();
    await tester.tap(find.byTooltip('停止生成'));
    next(AiActivity.appAction, AiPhase.applied);
    send(AiActivity.appAction, AiPhase.saved);
    await tester.pumpAndSettle();
    expect(find.textContaining('结果待核对'), findsOneWidget);
    expect(find.textContaining('本机操作：已执行'), findsNothing);
    expect(find.textContaining('保存成功'), findsNothing);
  });

  testWidgets('搜索正文时改词不交付旧结果，无服务时也可以搜', (tester) async {
    final service = _Service()..items = [];
    service.history.addAll([_item('1', '旧话题'), _item('2', '新话题')]);
    service.records['1'] = const [AiMessage(text: '原文', fromUser: true)];
    service.searching = Completer<List<String>>();
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _press(tester, '搜索历史');
    await tester.enterText(find.byType(TextField), '原文');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.enterText(find.byType(TextField), '新话题');
    service.searching!.complete(['1']);
    await tester.pumpAndSettle();
    expect(find.text('旧话题'), findsNothing);
    expect(find.widgetWithText(Card, '新话题'), findsOneWidget);
    expect(service.prompts, isEmpty);
  });

  testWidgets('历史标题即时筛选，提交后才搜本机问答，原问题只供复制', (tester) async {
    final service = _Service();
    service.history.addAll([_item('1', '课表'), _item('2', '复习')]);
    service.records['2'] = const [
      AiMessage(text: '怎么入门', fromUser: true),
      AiMessage(text: '试试 Dart', fromUser: false),
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _press(tester, '搜索历史');
    await tester.enterText(find.byType(TextField), '课表');
    await tester.pumpAndSettle();
    expect(find.text('复习'), findsNothing);
    await tester.enterText(find.byType(TextField), 'dart');
    await tester.pumpAndSettle();
    expect(find.text('复习'), findsNothing);
    expect(service.searchTerms, isEmpty);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(service.searchTerms, ['dart']);
    expect(service.messageReads, 0);
    expect(find.text('课表'), findsNothing);
    await _tapText(tester, '复习');
    expect(find.byTooltip('重新提问'), findsNothing);
    await _press(tester, '复制提问');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(service.prompts, isEmpty);
    await _ask(tester, '换个说法');
    expect(service.prompts, ['换个说法']);
    await _reply(tester, service, '合成回答');
  });

  testWidgets('重新提问仅复制原话，不重放校园查询、记忆指令或卡片', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '记住这个要求');
    service.lastTools!.onCard(
      const AiToolCard(
        title: '合成日程',
        range: '',
        rows: [],
        coverage: [],
        unknown: true,
      ),
    );
    await _reply(tester, service, '已返回');
    expect(find.textContaining('数据范围见本轮卡片'), findsOneWidget);
    await _press(tester, '重新提问');
    expect(service.prompts, hasLength(1));
    expect(find.text('本轮校园查询'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await _ask(tester, '记住新的要求');

    await _reply(tester, service, '回答');
    expect(find.text('合成日程'), findsOneWidget);
  });

  testWidgets('聊天页点个人记忆直接进入且一步返回，菜单不展示工具能力', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '更多操作');
    expect(find.text('工具能力'), findsNothing);
    await _tapText(tester, '个人记忆');
    expect(find.text('还没有个人记忆'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('UBAA 助手'), findsOneWidget);
    expect(find.text('选择服务'), findsNothing);
  });
}
