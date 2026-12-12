part of 'chat_test.dart';

class _HistorySync implements AiSyncService {
  @override
  Future<AiSyncState> state() async =>
      (enabled: true, hasKey: true, pendingId: null);
  @override
  Future<String> run({bool clearConfirmed = false}) async => '本机更新 1 条';
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外同步操作');
}

AiConversation _item(String id, String title) => AiConversation(
  id: id,
  serviceId: _one.id,
  title: title,
  updatedAt: DateTime(2026, 12, 12, 9, 30),
);

Future<void> _press(WidgetTester tester, String tooltip) async {
  await tester.tap(find.byTooltip(tooltip).first);
  await tester.pumpAndSettle();
}

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).last);
  await tester.pumpAndSettle();
}

Future<void> _reply(
  WidgetTester tester,
  _Service service,
  String answer,
) async {
  final id = service.ids.last;
  if (id != null) {
    if (!service.history.any((item) => item.id == id)) {
      service.history.insert(0, _item(id, service.created.last));
    }
    service.records[id] = [
      ...?service.records[id],
      AiMessage(text: service.prompts.last, fromUser: true),
      AiMessage(text: answer, fromUser: false),
    ];
  }
  service.output.add(answer);
  await service.output.close();
  await tester.pumpAndSettle();
}

void _historyTests() {
  _firstRoundTests();
  _persistenceTests();
  _historyManagementTests();
  _temporaryTests();
  _interruptionTests();
}

void _firstRoundTests() {
  testWidgets('首轮限流后转临时对话不残留原问题标题', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '不应留下的标题');
    service.output.addError(const AiException('限流'));
    await tester.pumpAndSettle();
    await _tapText(tester, '改用临时对话');
    expect(service.history, isEmpty);
    expect(service.prompts, hasLength(1));
  });

  for (final exit in [true, false]) {
    testWidgets('首轮收到片段后${exit ? '离开' : '停止'}，不留下空会话', (tester) async {
      final service = _Service();
      await _mount(tester, service);
      await _ask(tester, '首轮');
      service.output.add('片段');
      await tester.pump();
      if (exit) {
        await tester.pumpWidget(const SizedBox.shrink());
      } else {
        await _press(tester, '停止生成');
      }
      await tester.pumpAndSettle();
      expect(service.history, isEmpty);
      expect(service.output.hasListener, isFalse);
      if (!exit) {
        await _ask(tester, '第二次尝试');
        expect(service.ids.last, 'saved-2');
      }
    });
  }

  testWidgets('已完成首轮再遇失败或停止，保留原对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '保留标题');
    await _reply(tester, service, '完整回答');
    await _ask(tester, '失败');
    service.output.addError(const AiException('限流'));
    await tester.pumpAndSettle();
    await _ask(tester, '取消');
    await _press(tester, '停止生成');
    expect(service.ids, ['saved-1', 'saved-1', 'saved-1']);
    expect(service.history.single.title, '保留标题');
    expect(service.deleted, isEmpty);
  });
}

void _persistenceTests() {
  testWidgets('首次提问按首句创建会话，多轮复用 ID，新会话等发送才创建', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '  ');
    expect(service.created, isEmpty);
    await _ask(tester, '  复习   高数。第二句不用作标题  ');
    expect(service.created, ['复习 高数']);
    expect(service.ids, ['saved-1']);
    await _reply(tester, service, '复习提纲');
    await _ask(tester, '再详细一点');
    await _reply(tester, service, '详细说明');
    expect(service.ids, ['saved-1', 'saved-1']);
    await _press(tester, '新会话');
    expect(service.created, hasLength(1));
    expect(find.byType(MarkdownBody), findsNothing);
    await _ask(tester, '长标题' * 25);
    expect(service.created.last, '${'长标题' * 8}…');
    expect(service.ids.last, 'saved-2');
  });

  testWidgets('从历史恢复消息顺序和格式，继续提问使用原会话', (tester) async {
    final service = _Service()..history.add(_item('old', '旧会话'));
    service.records['old'] = const [
      AiMessage(text: '第一问', fromUser: true),
      AiMessage(text: '**答案**', fromUser: false),
      AiMessage(text: '未回答的问题', fromUser: true),
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '旧会话');
    expect(find.text('第一问'), findsOneWidget);
    expect(
      tester.widget<MarkdownBody>(find.byType(MarkdownBody)).data,
      '**答案**',
    );
    expect(find.text('未回答的问题'), findsOneWidget);
    expect(service.prompts, isEmpty);
    await _ask(tester, '追问');
    expect(service.ids, ['old']);
    expect(service.created, isEmpty);
  });

  testWidgets('未配置模型也能查看和清空本账号历史', (tester) async {
    final service = _Service()
      ..items.clear()
      ..history.add(_item('old', '旧会话'));
    service.records['old'] = const [AiMessage(text: '本机问题', fromUser: true)];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '旧会话');
    expect(find.text('本机问题'), findsOneWidget);
    expect(find.byTooltip('发送'), findsNothing);
    await _press(tester, '历史对话');
    await _press(tester, '清空历史');
    expect(find.textContaining('当前账号的全部本机对话'), findsOneWidget);
    await _tapText(tester, '确认清空');
    expect(service.history, isEmpty);
    expect(service.prompts, isEmpty);
  });

  testWidgets('历史可读全部问答，跨服务仅展示最近十轮的外发范围', (tester) async {
    final service = _Service()
      ..items = [_two]
      ..history.add(_item('old', '旧会话'));
    service.records['old'] = [
      for (var i = 0; i < 11; i++) ...[
        AiMessage(text: '第$i问', fromUser: true),
        AiMessage(text: '第$i答', fromUser: false),
      ],
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '旧会话');
    expect(find.text('第0问'), findsOneWidget);
    await _ask(tester, '追问');
    await tester.pumpAndSettle();
    expect(find.textContaining('最近最多 10 轮'), findsOneWidget);
    await _tapText(tester, '查看消息');
    expect(find.text('你：第0问'), findsNothing);
    expect(find.text('你：第1问'), findsOneWidget);
    expect(find.text('助手：第10答'), findsOneWidget);
    await _tapText(tester, '取消');
    expect(service.prompts, isEmpty);
  });

  testWidgets('恢复其他服务的对话，无法读取待外发消息时不可同意', (tester) async {
    final service = _Service()
      ..items = [_two]
      ..history.add(_item('old', '旧会话'));
    service.records['old'] = const [AiMessage(text: '本机问题', fromUser: true)];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '旧会话');
    service.messagesError = const AiException('不可读');
    await _ask(tester, '追问');
    await tester.pumpAndSettle();
    expect(find.textContaining('无法读取历史消息'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '同意并发送'))
          .onPressed,
      isNull,
    );
    await _tapText(tester, '取消');
    expect(service.prompts, isEmpty);
    expect(service.grants, isEmpty);
  });

  testWidgets('手动同步后不沿用旧接收方或操作目标，保留尚未发送的草稿', (tester) async {
    final service = _Service()..syncService = _HistorySync();
    await _mount(tester, service);
    await _ask(tester, '原问题');
    await _reply(tester, service, '原回答');
    await tester.enterText(find.byType(TextField), '草稿');
    await _press(tester, '模型服务');
    await _tapText(tester, '助手加密同步');
    await _tapText(tester, '手动同步');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('草稿'), findsOneWidget);
    expect(find.text('原问题'), findsNothing);
    expect(service.prompts, ['原问题']);
  });

  testWidgets('导入对话没有接收方，拒绝不发送，预览后内容变化须重新同意', (tester) async {
    final service = _Service()
      ..history.add(
        AiConversation(
          id: 'cloud',
          serviceId: '',
          title: '导入的记录',
          updatedAt: DateTime(2026),
        ),
      );
    service.records['cloud'] = const [
      AiMessage(text: '旧问题', fromUser: true),
      AiMessage(text: '旧答', fromUser: false),
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '导入的记录');
    await _ask(tester, '续聊');
    await tester.pumpAndSettle();
    expect(find.textContaining('one.example.org'), findsOneWidget);
    await _tapText(tester, '取消');
    expect(service.prompts, isEmpty);
    expect(service.grants, isEmpty);
    await _press(tester, '发送');
    service.revision++;
    service.records['cloud'] = const [
      AiMessage(text: '新问题', fromUser: true),
      AiMessage(text: '新答', fromUser: false),
    ];
    await _tapText(tester, '同意并发送');
    expect(service.prompts, isEmpty);
    expect(service.grants, isEmpty);
    await _ask(tester, '再问');
    await tester.pumpAndSettle();
    await _tapText(tester, '查看消息');
    expect(find.text('助手：新答'), findsOneWidget);
    await _tapText(tester, '同意并发送');
    expect(service.grants, [_one.id]);
    expect(service.prompts, ['再问']);
    await service.output.close();
    await tester.pumpAndSettle();
  });

  testWidgets('更换服务后可检查历史，拒绝保留草稿，再次同意才外发，切回仍需确认', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '原服务问题');
    await _reply(tester, service, '原服务回答');
    Future<void> switchTo(String name) async {
      await _press(tester, '模型服务');
      await _tapText(tester, name);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    await switchTo('备用服务');
    await _ask(tester, '第二问');
    await tester.pumpAndSettle();
    expect(find.textContaining('two.example.org'), findsOneWidget);
    expect(find.textContaining('本次提问'), findsOneWidget);
    await _tapText(tester, '查看消息');
    expect(find.text('助手：原服务回答'), findsOneWidget);
    await _tapText(tester, '取消');
    expect(service.grants, isEmpty);
    expect(service.prompts, ['原服务问题']);
    expect(service.history.single.id, 'saved-1');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '第二问',
    );
    await _press(tester, '发送');
    await _tapText(tester, '同意并发送');
    expect(service.grants, [_two.id]);
    await _reply(tester, service, '第二答');
    expect(service.ids, ['saved-1', 'saved-1']);
    await switchTo('常用服务');
    await _ask(tester, '第三问');
    await tester.pumpAndSettle();
    expect(find.textContaining('one.example.org'), findsOneWidget);
    expect(service.prompts, hasLength(2));
  });
}

void _historyManagementTests() {
  testWidgets('删除尚未完成时不返回旧对话，成功后清除当前内容', (tester) async {
    final service = _Service()..deleting = Completer<void>();
    await _mount(tester, service);
    await _ask(tester, '即将删除');
    await _reply(tester, service, '旧内容');
    await _press(tester, '历史对话');
    await _press(tester, '会话操作');
    await _tapText(tester, '删除');
    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 500));
    service.deleting!.complete();
    await tester.pumpAndSettle();
    expect(find.text('还没有历史对话'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownBody), findsNothing);
  });

  testWidgets('重命名需提交，删除需确认，当前会话被删除后再次提问创建新会话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '初始标题');
    await _reply(tester, service, '旧内容');
    await _press(tester, '历史对话');
    await _press(tester, '会话操作');
    await _tapText(tester, '重命名');
    await tester.enterText(find.byType(TextField).last, '  复习安排  ');
    expect(service.history.single.title, '初始标题');
    await _tapText(tester, '保存');
    expect(service.history.single.title, '复习安排');
    expect(find.text('复习安排'), findsWidgets);
    await _press(tester, '会话操作');
    await _tapText(tester, '删除');
    await _tapText(tester, '取消');
    expect(service.deleted, isEmpty);
    await _press(tester, '会话操作');
    await _tapText(tester, '删除');
    await _tapText(tester, '确认删除');
    expect(service.deleted, ['saved-1']);
    expect(find.text('还没有历史对话'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownBody), findsNothing);
    await _ask(tester, '重新开始');
    expect(service.ids.last, 'saved-2');
  });

  testWidgets('清空只在确认后执行，清空后不能继续使用旧会话', (tester) async {
    final service = _Service()..history.add(_item('other', '其他会话'));
    await _mount(tester, service);
    await _ask(tester, '当前问题');
    await _reply(tester, service, '回答');
    await _press(tester, '历史对话');
    await _press(tester, '清空历史');
    await _tapText(tester, '取消');
    expect(service.clears, 0);
    await _press(tester, '清空历史');
    await _tapText(tester, '确认清空');
    expect(service.clears, 1);
    expect(service.history, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _ask(tester, '新问题');
    expect(service.ids.last, 'saved-2');
  });
}

void _temporaryTests() {
  testWidgets('退出临时对话时清除草稿，避免带入常规对话', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tapText(tester, '临时对话');
    await tester.enterText(find.byType(TextField), '临时草稿');
    await _tapText(tester, '退出临时对话');
    expect(find.text('临时草稿'), findsNothing);
    expect(service.created, isEmpty);
  });

  testWidgets('临时对话支持本页多轮，开启新对话及离开时重置，不写历史', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tapText(tester, '临时对话');
    final resets = service.resets;
    await _ask(tester, '第一次');
    await _reply(tester, service, '回答一');
    await _ask(tester, '继续');
    await _reply(tester, service, '回答二');
    expect(service.ids, [null, null]);
    expect(service.created, isEmpty);
    expect(service.resets, resets);
    expect(find.byType(MarkdownBody), findsNWidgets(2));
    await _press(tester, '新会话');
    expect(service.resets, greaterThan(resets));
    expect(find.byType(MarkdownBody), findsNothing);
    await _ask(tester, '仍是临时对话');
    expect(service.ids.last, isNull);
    final beforeExit = service.resets;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(service.output.hasListener, isFalse);
    expect(service.resets, greaterThan(beforeExit));
  });

  testWidgets('建会话失败不自动发送，改为临时对话后由用户决定是否发送原文', (tester) async {
    final service = _Service()..createError = const AiException('无法保存会话');
    await _mount(tester, service);
    await _ask(tester, '保留提问');
    await tester.pumpAndSettle();
    expect(service.prompts, isEmpty);
    expect(find.text('无法保存会话'), findsOneWidget);
    await _tapText(tester, '改用临时对话');
    expect(service.prompts, isEmpty);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '保留提问',
    );
    await _press(tester, '发送');
    expect(service.ids, [null]);
    await _press(tester, '停止生成');
    await _tapText(tester, '退出临时对话');
    service.createError = null;
    await _ask(tester, '常规问题');
    expect(service.ids.last, isNotNull);
  });

  testWidgets('历史读取失败可重试，恢复失败可切换到临时对话', (tester) async {
    final service = _Service()
      ..history.add(_item('old', '旧会话'))
      ..historyError = const AiException('无法读取历史');
    await _mount(tester, service);
    await _press(tester, '历史对话');
    expect(find.text('无法读取历史'), findsOneWidget);
    service.historyError = null;
    service.messagesError = const AiException('读取内容失败');
    await _tapText(tester, '重试');
    await _tapText(tester, '旧会话');
    expect(find.text('读取内容失败'), findsOneWidget);
    await _tapText(tester, '改用临时对话');
    await _ask(tester, '临时提问');
    expect(service.ids, [null]);
  });
}

void _interruptionTests() {
  testWidgets('恢复失败后重试同一条历史记录，不发送模型请求', (tester) async {
    final service = _Service()
      ..history.add(_item('old', '旧会话'))
      ..messagesError = const AiException('暂时无法恢复');
    service.records['old'] = const [AiMessage(text: '已恢复', fromUser: true)];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '旧会话');
    service.messagesError = null;
    await _tapText(tester, '重试');
    expect(find.text('已恢复'), findsOneWidget);
    expect(service.prompts, isEmpty);
  });

  testWidgets('创建期间停止不发请求，旧结果不覆盖下一次提问', (tester) async {
    final pending = Completer<String>();
    final service = _Service()..creating = pending;
    await _mount(tester, service);
    await _ask(tester, '慢请求');
    expect(service.prompts, isEmpty);
    await _press(tester, '停止生成');
    service.creating = null;
    await _ask(tester, '新请求');
    pending.complete('late');
    await tester.pumpAndSettle();
    expect(service.prompts, ['新请求']);
    expect(service.ids, ['saved-2']);
    await _reply(tester, service, '新回答');
    expect(service.history.single.id, 'saved-2');
  });

  testWidgets('恢复中切换账号，旧记录不能显示或被带入新会话', (tester) async {
    final first = _Service()
      ..history.add(_item('old', '旧会话'))
      ..restoring = Completer<List<AiMessage>>();
    await _mount(tester, first);
    await _press(tester, '历史对话');
    await tester.tap(find.text('旧会话'));
    await tester.pump();
    final second = _Service();
    await _mount(tester, second);
    first.restoring!.complete(const [AiMessage(text: '旧消息', fromUser: true)]);
    await tester.pumpAndSettle();
    expect(find.text('旧消息'), findsNothing);
    await _ask(tester, '当前问题');
    expect(second.ids, ['saved-1']);
  });
}
