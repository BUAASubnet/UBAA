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

Future<void> _mountMemories(
  WidgetTester tester,
  _Service service, [
  ValueNotifier<int>? scope,
]) async {
  final generation = scope ?? ValueNotifier(0);
  if (scope == null) addTearDown(generation.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiMemoriesPage(service: service.memories, generation: generation),
    ),
  );
  await tester.pumpAndSettle();
}

void _memoryTests() {
  testWidgets('添加、编辑和撤销编辑保留原 ID，不新增重复记忆', (tester) async {
    final service = _Service();
    final memory = service.memories;
    await _mountMemories(tester, service);
    await _tap(tester, find.text('添加记忆'));
    await _tap(tester, find.text('保存'));
    expect(find.text('请填写记忆内容'), findsOneWidget);
    await _fill(tester, '记忆内容', '  每天上午学高数  ');
    expect(find.text('请填写记忆内容'), findsNothing);
    expect(find.text('7 字'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    expect(memory.items.single.content, '每天上午学高数');
    final id = memory.items.single.id;
    // 点击记忆卡片正文即可进入编辑，且显示上次更新时间
    await _tap(tester, find.text('每天上午学高数'));
    expect(find.textContaining('上次更新'), findsOneWidget);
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
    await _mountMemories(tester, service);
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

  testWidgets('模型服务页不再包含清除本机 AI 数据按钮与个人记忆子入口', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    expect(find.text('清除本机 AI 数据'), findsNothing);
    expect(find.text('个人记忆'), findsNothing);
  });

  testWidgets('记忆读取失败不展示底层错误，可重试；作用域变更关闭旧编辑页', (tester) async {
    final service = _Service();
    final scope = ValueNotifier(0);
    addTearDown(scope.dispose);
    service.memories.error = StateError('内部异常');
    await _mountMemories(tester, service, scope);
    expect(find.textContaining('内部异常'), findsNothing);
    service.memories.error = null;
    await _tap(tester, find.text('重试'));
    await _tap(tester, find.text('添加记忆'));
    await _fill(tester, '记忆内容', '旧账号草稿');
    scope.value++;
    await tester.pumpAndSettle();
    expect(find.text('旧账号草稿'), findsNothing);
    expect(service.memories.items, isEmpty);
  });
}
