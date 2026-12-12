part of 'settings_test.dart';

void _studyTests() {
  testWidgets('多项提醒按截止日汇总，展开后可跟进非首项', (tester) async {
    final service = _Service();
    service.memories.enabled = true;
    for (final day in ['08', '03']) {
      await service.memories.save(
        kind: AiMemoryKind.goal,
        topic: '目标$day',
        text: '阅读',
        study: AiMemoryStudy(
          dueDate: '2099-06-$day',
          status: AiGoalStatus.active,
          followUp: true,
        ),
      );
    }
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.textContaining('目标提醒 · 2 项'));
    final reminder = find.byType(ExpansionTile);
    final first = find.descendant(of: reminder, matching: find.text('目标03'));
    final last = find.descendant(of: reminder, matching: find.text('目标08'));
    expect(tester.getTopLeft(first).dy, lessThan(tester.getTopLeft(last).dy));
    await _tap(tester, last);
    expect(
      tester.widget<TextField>(_field('目标期限')).controller!.text,
      '2099-06-08',
    );
  });

  testWidgets('关闭记忆不展示提醒或复习入口，重新启用后可只复习收藏', (tester) async {
    final service = _Service();
    await service.memories.save(
      kind: AiMemoryKind.goal,
      topic: '阅读',
      text: '两章',
      study: const AiMemoryStudy(followUp: true, status: AiGoalStatus.active),
    );
    for (final topic in ['导数', '积分']) {
      await service.memories.save(
        kind: AiMemoryKind.learningExperience,
        topic: topic,
        text: '笔记',
        study: AiMemoryStudy(favorite: topic == '积分', course: '微积分'),
      );
    }
    await _mount(tester, service);
    Future<void> tap(String label) => _tap(tester, find.text(label).last);
    await tap('个人记忆');
    expect(find.textContaining('目标提醒'), findsNothing);
    expect(find.text('跨课程复习'), findsNothing);
    await tap('使用个人记忆');
    await tap('同意并启用');
    expect(find.textContaining('目标提醒'), findsOneWidget);
    await tap('跨课程复习');
    await tap('仅看收藏');
    expect(find.text('导数'), findsNothing);
    expect(find.text('积分'), findsOneWidget);
    expect(find.text('下一张'), findsNothing);
    await _mount(tester, _Service());
    expect(find.text('积分'), findsNothing);
  });

  testWidgets('学习经历可选已加载课程和学期，用户可修改，不重复查询学校', (tester) async {
    const course = CourseHubCourse(
      key: 'fixture',
      name: '概率论',
      courseCode: null,
      credit: null,
      teachers: [],
      slots: [],
      nextClass: null,
      spocCourses: [],
      judgeLinks: [],
      assignments: [],
      exams: [],
      grades: [],
    );
    final service = _Service();
    service.memories.enabled = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AiSettingsPage(
          service: service,
          courseHub: () =>
              const CourseHubSnapshot(termName: '春季', courses: [course]),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String label) => _tap(tester, find.text(label).last);
    await tap('个人记忆');
    await tap('添加记忆');
    await tap('学习经历');
    await _fill(tester, '主题', '期望');
    await _fill(tester, '内容', '例题');
    await _tap(tester, find.byTooltip('选择已加载课程'));
    await tap('概率论');
    await tap('保存');
    expect(service.memories.items.single.study?.course, '概率论');
    expect(service.memories.items.single.study?.term, '春季');
    expect(service.tests, isEmpty);
  });

  testWidgets('目标可设置期限与进度，主动开启提醒后跟进，完成和暂停不提醒', (tester) async {
    final service = _Service();
    service.memories.enabled = true;
    await _mount(tester, service);
    Future<void> tap(String label) => _tap(tester, find.text(label).last);
    await tap('个人记忆');
    await tap('添加记忆');
    await tap('目标');
    await _fill(tester, '主题', '阅读');
    await _fill(tester, '内容', '读完三章');
    await _fill(tester, '目标期限', '2026-02-30');
    await _fill(tester, '进度（%）', '35');
    await tap('保存');
    expect(service.memories.items, isEmpty);
    await _fill(tester, '目标期限', '2001-03-05');
    await tap('保存');
    expect(find.textContaining('35%'), findsOneWidget);
    expect(find.textContaining('已过期'), findsNothing);
    await tap('跟进目标');
    await tester.drag(find.byType(ListView).last, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tap('在个人记忆页提醒我');
    await tap('保存');
    expect(find.textContaining('已过期'), findsOneWidget);
    await tap('跟进目标');
    await tester.drag(find.byType(ListView).last, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tap('已暂停');
    await tap('保存');
    expect(find.textContaining('已过期'), findsNothing);
    await tap('跟进目标');
    await tester.drag(find.byType(ListView).last, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tap('已完成');
    await tap('保存');
    expect(find.textContaining('100%'), findsOneWidget);
    expect(find.textContaining('已过期'), findsNothing);
    await tap('撤销编辑');
    expect(find.textContaining('35%'), findsOneWidget);
    expect(service.tests, isEmpty);
  });

  testWidgets('同一知识点跨课程收藏复习，翻卡后切换课程不泄露上一张笔记', (tester) async {
    final service = _Service();
    service.memories.enabled = true;
    await _mount(tester, service);
    Future<void> tap(String label) => _tap(tester, find.text(label).last);
    await tap('个人记忆');
    for (final name in ['数学', '物理']) {
      await tap('添加记忆');
      await tap('学习经历');
      await _fill(tester, '主题', '向量');
      await _fill(tester, '内容', '$name笔记');
      await _fill(tester, '课程', name);
      await _fill(tester, '学期', '秋季');
      await tap('收藏知识点');
      await tap('保存');
    }
    await tap('跨课程复习');
    expect(find.text('向量'), findsOneWidget);
    expect(find.text('数学笔记'), findsNothing);
    expect(find.text('物理笔记'), findsNothing);
    await tap('查看笔记');
    final mathFirst = find.text('数学笔记').evaluate().isNotEmpty;
    expect(find.text(mathFirst ? '数学笔记' : '物理笔记'), findsOneWidget);
    await tap('下一张');
    expect(find.text('数学笔记'), findsNothing);
    expect(find.text('物理笔记'), findsNothing);
    await tap('查看笔记');
    expect(find.text(mathFirst ? '物理笔记' : '数学笔记'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('搜索记忆'));
    await tester.enterText(find.byType(TextField), '物理');
    await tester.pumpAndSettle();
    expect(find.text('数学笔记'), findsNothing);
    expect(find.text('物理笔记'), findsOneWidget);
    expect(service.tests, isEmpty);
  });
}
