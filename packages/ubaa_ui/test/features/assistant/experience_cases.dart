part of 'chat_test.dart';

void _experienceTests() {
  testWidgets('仅本轮真实工具事件能更新进度，停止后不接收旧回执', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '帮我看看');
    final send = service.lastTools!.onEvent!;
    send(AiActivity.memory, AiPhase.started);
    await tester.pump();
    expect(find.textContaining('个人记忆：执行中'), findsOneWidget);
    send(AiActivity.memory, AiPhase.completed);
    await _reply(tester, service, '已经记住了');
    expect(find.textContaining('个人记忆：调用结束'), findsOneWidget);
    expect(find.textContaining('个人记忆：保存成功'), findsNothing);
    await _ask(tester, '另一轮');
    final next = service.lastTools!.onEvent!;
    next(AiActivity.business, AiPhase.submitting);
    await tester.pump();
    await tester.tap(find.byTooltip('停止生成'));
    next(AiActivity.business, AiPhase.applied);
    send(AiActivity.memory, AiPhase.saved);
    await tester.pumpAndSettle();
    expect(find.textContaining('结果待核对'), findsOneWidget);
    expect(find.textContaining('办理成功'), findsNothing);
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
    expect(find.widgetWithText(ListTile, '新话题'), findsOneWidget);
    expect(service.prompts, isEmpty);
  });

  testWidgets('短屏键盘下仍可编辑多行消息和发送', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _mount(tester, _Service());
    await _press(tester, '校园查询');
    await _tapText(tester, '允许本轮查询');
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行\n第四行');
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(find.byTooltip('发送')).dy, lessThan(288));
  });

  testWidgets('历史标题即时筛选，提交后才搜本机问答，打开结果可改写原问题', (tester) async {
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
    await _press(tester, '重新提问');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '怎么入门',
    );
    expect(service.prompts, isEmpty);
    await _ask(tester, '换个说法');
    expect(service.prompts, ['换个说法']);
    await _reply(tester, service, '合成回答');
  });

  testWidgets('重新提问仅复制原话，不重放校园查询、记忆指令或卡片', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '校园查询');
    await _tapText(tester, '允许本轮查询');
    await _ask(tester, '记住这个要求');
    expect(find.textContaining('等待校园工具结果'), findsOneWidget);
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
    expect(find.textContaining('已收到校园工具卡片'), findsOneWidget);
    await _press(tester, '工具能力');
    expect(find.textContaining('已收到原生工具卡片'), findsOneWidget);
    await _tapText(tester, '知道了');
    await _press(tester, '校园查询');
    await _tapText(tester, '允许本轮查询');
    await _press(tester, '重新提问');
    expect(service.prompts, hasLength(1));
    expect(find.text('本轮校园查询'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await _ask(tester, '记住新的要求');
    expect(service.lastTools!.campusQuery, isFalse);
    expect(service.lastTools!.decide, isNull);
    await _reply(tester, service, '回答');
    expect(find.text('合成日程'), findsOneWidget);
  });

  testWidgets('纯文本自称调用工具不算证据，查看能力不发探测请求', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '工具能力');
    expect(find.textContaining('尚未验证'), findsWidgets);
    expect(service.prompts, isEmpty);
    await _tapText(tester, '知道了');
    await _press(tester, '校园查询');
    await _tapText(tester, '允许本轮查询');
    await _ask(tester, '问课表');
    await _reply(tester, service, '我成功调用了工具');
    expect(find.textContaining('未收到校园工具卡片'), findsOneWidget);
    await _press(tester, '工具能力');
    expect(find.textContaining('尚未验证'), findsWidgets);
    expect(service.prompts, hasLength(1));
  });

  testWidgets('手机助手半屏和全屏共用同一草稿和对话，弹键盘不遮输入框', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = _Service();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AssistantEntry(
          service: service,
          child: Scaffold(body: Builder(builder: AssistantEntry.home)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _press(tester, '打开 UBAA 助手');
    final input = find.descendant(
      of: find.byType(AiChatPage),
      matching: find.byType(TextField),
    );
    expect(tester.getTopLeft(find.byType(AppBar)).dy, greaterThan(280));
    await tester.enterText(input, '手机草稿');
    await _press(tester, '展开全屏');
    expect(tester.getTopLeft(find.byType(AppBar)).dy, lessThan(30));
    await _press(tester, '切换半屏');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(input).dy, lessThan(524));
    expect(tester.widget<TextField>(input).controller!.text, '手机草稿');
    expect(service.prompts, isEmpty);
  });

  testWidgets('设置清除本机数据后返回不再展示旧对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '旧问题');
    await _reply(tester, service, '旧回答');
    await _press(tester, '模型服务');
    await _tapText(tester, '清除本机 AI 数据');
    await _tapText(tester, '确认清除');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(service.clears, 1);
    expect(find.text('旧问题'), findsNothing);
    expect(find.text('旧回答'), findsNothing);
  });
}
