part of 'chat_test.dart';

class _LocalMemory implements AiMemoryService {
  @override
  Future<AiMemorySnapshot> read() async => (
    enabled: true,
    items: [
      AiMemory(
        id: 'fixture',
        kind: AiMemoryKind.goal,
        topic: '复习',
        text: '仅在本机查看的内容',
        updatedAt: DateTime(2026),
        inferred: false,
      ),
    ],
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外的记忆操作');
}

void _campusTests() {
  testWidgets('推断记忆逐条确认，保存不等于允许模型读取正文', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '我通常下午自习，选座时偏爱靠窗。');
    final decide = service.lastTools!.decide!;
    for (final (topic, text, accept) in [
      ('自习', '下午自习', false),
      ('选座', '偏爱靠窗', true),
    ]) {
      final decision = decide(
        AiMemoryRequest(
          AiMemoryAction.confirm,
          kind: AiMemoryKind.preference,
          topic: topic,
          text: text,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(text), findsOneWidget);
      expect(find.textContaining('选择本轮参考的类别和主题'), findsOneWidget);
      expect(find.textContaining('在问题中提及该主题'), findsOneWidget);
      await _tapText(tester, accept ? '确认保存' : '取消');
      expect(await decision, accept ? 0 : -1);
    }
    await _reply(tester, service, '已处理');
  });
  testWidgets('个人查询单独授予，筛选条件留在本机，不继承到下一轮', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '校园查询');
    await tester.tap(find.byType(DropdownButton<AiReadTopic>));
    await tester.pumpAndSettle();
    await _tapText(tester, '成绩与学分');
    expect(find.textContaining('只收到查询状态'), findsOneWidget);
    await tester.enterText(
      find.widgetWithText(TextField, '学期名称或代码（可选）'),
      '秋季学期',
    );
    await tester.enterText(find.byType(TextField).last, '私有课程名');
    await _tapText(tester, '允许本轮查询');
    await _ask(tester, '查一下');
    expect(service.lastTools!.record?.topic, AiReadTopic.grades);
    expect(service.lastTools!.record?.filter, '私有课程名');
    expect(service.lastTools!.record?.term, '秋季学期');
    expect(service.lastTools!.campusQuery, isFalse);
    expect(service.prompts, ['查一下']);
    await _reply(tester, service, '已显示');
    await _ask(tester, '下一轮');
    expect(service.lastTools!.record, isNull);
    await _reply(tester, service, '完成');
  });
  testWidgets('本轮记忆由本机选择，不把正文拼进提问，下一轮不继承主题', (tester) async {
    final service = _Service()..memory = _LocalMemory();
    await _mount(tester, service);
    await _press(tester, '本轮参考记忆');
    expect(find.textContaining('one.example.org'), findsOneWidget);
    expect(find.textContaining('仅在本机'), findsNothing);
    await _tapText(tester, '复习');
    await _ask(tester, '帮我复习');
    expect(service.lastTools!.recall, (kind: AiMemoryKind.goal, topic: '复习'));
    expect(service.prompts, ['帮我复习']);
    await _reply(tester, service, '完成');
    await _ask(tester, '继续复习');
    expect(service.lastTools!.recall, isNull);
    await _reply(tester, service, '完成');
  });
  for (final change in ['取消选择', '切换服务', '临时对话']) {
    testWidgets('手选记忆后$change，发送时不带正文授权', (tester) async {
      final service = _Service()..memory = _LocalMemory();
      await _mount(tester, service);
      await _press(tester, '本轮参考记忆');
      expect(find.textContaining('one.example.org'), findsOneWidget);
      expect(find.textContaining('不选择就不发送记忆正文'), findsOneWidget);
      if (change == '取消选择') {
        await _tapText(tester, '取消');
      } else {
        await _tapText(tester, '复习');
        if (change == '切换服务') {
          await _press(tester, '模型服务');
          await _tapText(tester, '备用服务');
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.textContaining('model-b'), findsOneWidget);
        } else {
          await _tapText(tester, '临时对话');
        }
      }
      await _ask(tester, '请参考我的复习习惯');
      expect(service.lastTools!.recall, isNull);
      if (change == '临时对话') expect(service.lastTools!.decide, isNull);
      await _reply(tester, service, '完成');
    });
  }
  testWidgets('临时对话显示当前服务的持续许可，换服务后不沿用，也不自动授予本轮查询', (tester) async {
    final service = _Service()
      ..items = [
        AiModelProfile(
          id: _one.id,
          name: _one.name,
          baseUrl: _one.baseUrl,
          model: _one.model,
          campusAccess: true,
        ),
        _two,
      ];
    await _mount(tester, service);
    await _tapText(tester, '临时对话');
    expect(find.textContaining('已持续允许向 常用服务'), findsOneWidget);
    await _press(tester, '模型服务');
    await _tapText(tester, '备用服务');
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('已持续允许'), findsNothing);
    await _ask(tester, '明天有什么课');
    expect(service.lastTools!.campusQuery, isFalse);
    expect(service.lastTools!.decide, isNull);
    expect(service.ids.single, isNull);
    await _reply(tester, service, '请先允许校园查询');
  });

  testWidgets('临时对话可明确允许本次校园查询，取消不发送', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tapText(tester, '临时对话');
    await _press(tester, '校园查询');
    expect(find.textContaining('one.example.org'), findsOneWidget);
    expect(find.textContaining('本机日程标题'), findsOneWidget);
    expect(find.textContaining('北京研讨室预约'), findsOneWidget);
    expect(find.textContaining('具体冲突时段只在本机显示'), findsOneWidget);
    expect(find.textContaining('不发送预约详情'), findsOneWidget);
    expect(find.textContaining('查询许可不等于写入授权'), findsOneWidget);
    expect(find.textContaining('只问建议'), findsOneWidget);
    expect(find.textContaining('明确委托排期'), findsOneWidget);
    expect(find.textContaining('逐条确认'), findsOneWidget);
    expect(find.textContaining('全部权限'), findsOneWidget);
    expect(find.textContaining('选中建议加入日程后才会写入'), findsNothing);
    await _tapText(tester, '取消');
    expect(service.prompts, isEmpty);
    expect(service.created, isEmpty);
  });

  testWidgets('校区由用户指定，本机卡片与回答分开，授权只用一轮', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _press(tester, '校园查询');
    await _tapText(tester, '沙河');
    await _tapText(tester, '允许本轮查询');
    await _ask(tester, '查空教室');
    final tools = service.lastTools!;
    expect(tools.campus, AiCampus.shahe);
    expect(tools.campusQuery, isTrue);
    tools.onCard(
      const AiToolCard(
        title: '空教室',
        range: '周日',
        rows: [
          (title: '101', location: '教学楼', timing: '08:00–08:45', source: null),
        ],
        coverage: ['课表：缺失'],
        unknown: false,
      ),
    );
    await _reply(tester, service, '请看结果');
    expect(find.text('空教室'), findsOneWidget);
    for (final label in ['教学楼', '08:00–08:45', '课表：缺失']) {
      expect(find.textContaining(label), findsOneWidget);
    }
    await _ask(tester, '下一个问题');
    expect(service.lastTools?.campusQuery, isNot(true));
    tools.onCard(
      const AiToolCard(
        title: '迟到',
        range: '',
        rows: [],
        coverage: [],
        unknown: true,
      ),
    );
    await _reply(tester, service, '第二轮结束');
    expect(find.text('迟到'), findsNothing);
  });
  testWidgets('全部权限也必须确认推断，歧义删除先选再确认', (tester) async {
    final service = _Service()
      ..items = [
        const AiModelProfile(
          id: 'a',
          name: '常用',
          baseUrl: 'https://one.example.org',
          model: 'test',
          fullAccess: true,
        ),
      ];
    await _mount(tester, service);
    await _ask(tester, '记住我喜欢早起');
    final decide = service.lastTools!.decide!;
    final result = decide(
      const AiMemoryRequest(
        AiMemoryAction.confirm,
        kind: AiMemoryKind.preference,
        topic: '起床',
        text: '我喜欢早起',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('我喜欢早起'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(await result, -1);
    final selection = decide(
      const AiMemoryRequest(
        AiMemoryAction.choose,
        topic: '自习',
        choices: ['清晨', '午后'],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('午后'));
    await tester.pump();
    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(await selection, 1);
    const labels = [
      '周末复习英语\n已暂停 · 35% · 2027-05-19 到期',
      '周末复习英语\n已暂停 · 70% · 2027-05-19 到期',
    ];
    final goal = decide(
      const AiMemoryRequest(
        AiMemoryAction.choose,
        topic: '语言',
        choices: labels,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('下次同步时'), findsOneWidget);
    expect(find.text(labels.last), findsOneWidget);
    await tester.tap(find.text(labels.first));
    await tester.pump();
    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(await goal, 0);
    await _reply(tester, service, '完成');
    expect(await decide(const AiMemoryRequest(AiMemoryAction.show)), -1);
  });
}
