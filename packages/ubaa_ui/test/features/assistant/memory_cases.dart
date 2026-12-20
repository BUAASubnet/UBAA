part of 'settings_test.dart';

class _Memories implements AiMemoryService {
  int reads = 0;
  final items = <AiMemory>[];
  Object? error;
  @override
  Future<List<AiMemory>> read() async {
    reads++;
    if (error case final e?) throw e;
    return List.of(items);
  }

  @override
  Future<void> save({String? id, required String content}) async {
    items.removeWhere((e) => e.id == id);
    items.add(
      AiMemory(
        id: id ?? 'id-${items.length}',
        content: content,
        updatedAt: DateTime(2026),
      ),
    );
  }

  @override
  Future<void> delete(String id) async => items.removeWhere((e) => e.id == id);
  @override
  Future<void> clear() async => items.clear();
}

void _memoryTests() {
  testWidgets('聊天菜单直接打开个人记忆', (tester) async {
    final service = _Service()..items.add(_first);
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('更多操作'));
    await _tap(tester, find.text('个人记忆'));
    expect(find.text('还没有个人记忆'), findsOneWidget);
    expect(service.memories.reads, 1);
  });

  testWidgets('添加、编辑和撤销编辑保留原 ID，不新增重复记忆', (tester) async {
    final service = _Service();
    final memory = service.memories;
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.text('添加记忆'));
    await _fill(tester, '记忆内容', '  每天上午学高数  ');
    await _tap(tester, find.text('保存'));
    expect(memory.items.single.content, '每天上午学高数');
    final id = memory.items.single.id;
    await _tap(tester, find.byTooltip('编辑记忆'));
    await _fill(tester, '记忆内容', '改为晚上复习');
    await _tap(tester, find.text('保存'));
    expect(memory.items.single.content, '改为晚上复习');
    await _tap(tester, find.text('撤销编辑'));
    final restored = memory.items.single;
    expect(restored.id, id);
    expect(restored.content, '每天上午学高数');
  });

  testWidgets('本机搜索记忆正文，删除可撤销，清空后不允许恢复', (tester) async {
    final service = _Service();
    final memory = service.memories;
    await memory.save(content: '复习计划：学完 Dart');
    await memory.save(content: '回答风格简短直接');
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.byTooltip('搜索记忆'));
    await tester.enterText(find.byType(TextField), 'dart');
    await tester.pumpAndSettle();
    expect(find.text('回答风格简短直接'), findsNothing);
    expect(find.text('复习计划：学完 Dart'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '简短');
    await tester.pumpAndSettle();
    expect(find.text('复习计划：学完 Dart'), findsNothing);
    expect(memory.reads, 1);
    await _tap(tester, find.byTooltip('删除记忆'));
    await _tap(tester, find.text('确认删除'));
    expect(memory.items, hasLength(1));
    await _tap(tester, find.text('撤销删除'));
    expect(memory.items.last.content, '回答风格简短直接');
    expect(find.text('撤销删除'), findsNothing);
    await _tap(tester, find.byTooltip('删除记忆'));
    await _tap(tester, find.text('确认删除'));
    await _tap(tester, find.byTooltip('清空记忆'));
    await _tap(tester, find.text('确认清空'));
    expect(memory.items, isEmpty);
    expect(find.text('撤销删除'), findsNothing);
    expect(service.tests, isEmpty);
  });

  testWidgets('独立清除本机助手数据需确认，失败不声称成功并可重试', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.text('清除本机 AI 数据'));
    expect(find.textContaining('不删除日程'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(service.localClears, 0);
    service.clearError = StateError('底层异常');
    await _tap(tester, find.text('清除本机 AI 数据'));
    await _tap(tester, find.text('确认清除'));
    expect(find.textContaining('未全部清除'), findsOneWidget);
    expect(find.textContaining('底层异常'), findsNothing);
    service.clearError = null;
    await _tap(tester, find.text('清除本机 AI 数据'));
    await _tap(tester, find.text('确认清除'));
    expect(service.localClears, 2);
    expect(find.text('还没有模型服务'), findsOneWidget);
    expect(service.tests, isEmpty);
  });

  testWidgets('记忆读取失败不展示底层错误，可重试；账号更换关闭旧编辑页', (tester) async {
    final service = _Service();
    service.memories.error = StateError('内部异常');
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    expect(find.textContaining('内部异常'), findsNothing);
    service.memories.error = null;
    await _tap(tester, find.text('重试'));
    await _tap(tester, find.text('添加记忆'));
    await _fill(tester, '记忆内容', '旧账号草稿');
    await _mount(tester, _Service());
    expect(find.text('旧账号草稿'), findsNothing);
    expect(service.memories.items, isEmpty);
  });
}
