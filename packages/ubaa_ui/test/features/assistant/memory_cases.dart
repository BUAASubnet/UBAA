part of 'settings_test.dart';

class _Memories implements AiMemoryService {
  bool enabled = true;
  int reads = 0;
  final items = <AiMemory>[];
  Object? error;
  bool damaged = false;
  @override
  Future<AiMemorySnapshot> read() async {
    reads++;
    if (damaged && items.isNotEmpty) throw const AiException('记忆解密失败');
    if (error case final e?) throw e;
    return (enabled: enabled, items: List.of(items));
  }

  @override
  Future<void> setEnabled(bool value) async => enabled = value;
  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
  }) async {
    items.removeWhere((e) => e.id == id);
    items.add(
      AiMemory(
        id: id ?? 'id-${items.length}',
        kind: kind,
        topic: topic,
        text: text,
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
  testWidgets('撤销编辑恢复类别、主题和原文，不新增重复记忆', (tester) async {
    final service = _Service();
    final memory = service.memories..enabled = true;
    await memory.save(kind: AiMemoryKind.goal, topic: '原主题', text: '原内容');
    final id = memory.items.single.id;
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.byTooltip('编辑记忆'));
    await _tap(tester, find.text('偏好'));
    await _fill(tester, '主题', '新主题');
    await _fill(tester, '内容', '新内容');
    await _tap(tester, find.text('保存'));
    expect(memory.items.single.text, '新内容');
    await _tap(tester, find.text('撤销编辑'));
    final restored = memory.items.single;
    expect(restored.id, id);
    expect(restored.kind, AiMemoryKind.goal);
    expect(restored.topic, '原主题');
    expect(restored.text, '原内容');
  });

  testWidgets('本机搜索记忆类别和正文，删除可撤销，清空后不允许恢复', (tester) async {
    final service = _Service();
    final memory = service.memories..enabled = true;
    await memory.save(kind: AiMemoryKind.goal, topic: '复习', text: '学完 Dart');
    await memory.save(kind: AiMemoryKind.preference, topic: '格式', text: '简短');
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.byTooltip('搜索记忆'));
    await tester.enterText(find.byType(TextField), 'dart');
    await tester.pumpAndSettle();
    expect(find.text('格式'), findsNothing);
    expect(find.text('复习'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '偏好');
    await tester.pumpAndSettle();
    expect(find.text('复习'), findsNothing);
    expect(memory.reads, 1);
    await _tap(tester, find.byTooltip('删除记忆'));
    await _tap(tester, find.text('确认删除'));
    expect(memory.items, hasLength(1));
    await _tap(tester, find.text('撤销删除'));
    expect(memory.items.last.text, '简短');
    expect(memory.items.last.kind, AiMemoryKind.preference);
    expect(find.text('撤销删除'), findsNothing);
    await _tap(tester, find.byTooltip('删除记忆'));
    await _tap(tester, find.text('确认删除'));
    await _tap(tester, find.byTooltip('清空记忆'));
    await _tap(tester, find.text('确认清空'));
    expect(memory.items, isEmpty);
    expect(find.text('撤销删除'), findsNothing);
    expect(service.tests, isEmpty);
  });

  testWidgets('关闭记忆时撤销不自动启用，离开页面后丢弃旧内容', (tester) async {
    final service = _Service();
    await service.memories.setEnabled(false);
    await service.memories.save(
      kind: AiMemoryKind.goal,
      topic: '目标',
      text: '合成',
    );
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    await _tap(tester, find.byTooltip('删除记忆'));
    await _tap(tester, find.text('确认删除'));
    expect(find.textContaining('启用后可撤销'), findsOneWidget);
    expect(service.memories.enabled, isFalse);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _tap(tester, find.text('个人记忆'));
    expect(find.textContaining('撤销'), findsNothing);
    expect(service.memories.items, isEmpty);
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

  testWidgets('启用前说明外发范围，取消不生效；手动增改后关闭仍可查看和删除', (tester) async {
    final service = _Service();
    final memory = service.memories..enabled = false;
    await _mount(tester, service);
    expect(memory.reads, 0);
    Future<void> tap(String label) => _tap(tester, find.text(label).last);
    await tap('个人记忆');
    await tap('使用个人记忆');
    for (final phrase in ['所选模型服务', '临时对话', '按需将相关记忆正文', '逐次确认']) {
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(phrase),
        ),
        findsOneWidget,
      );
    }
    await tap('取消');
    expect(memory.enabled, isFalse);
    await tap('使用个人记忆');
    await tap('同意并启用');
    await tap('添加记忆');
    await tap('目标');
    await _fill(tester, '主题', '  复习  ');
    await _fill(tester, '内容', '  每天一题 ');
    await tap('保存');
    expect(memory.items.single.kind, AiMemoryKind.goal);
    expect(memory.items.single.topic, '复习');
    expect(memory.items.single.text, '每天一题');
    await _tap(tester, find.byTooltip('编辑记忆'));
    await tap('学习经历');
    await _fill(tester, '内容', '已学到第三章');
    await tap('保存');
    expect(memory.items.single.kind, AiMemoryKind.learningExperience);
    await tap('使用个人记忆');
    expect(memory.enabled, isFalse);
    expect(find.text('已学到第三章'), findsOneWidget);
    expect(find.byTooltip('编辑记忆'), findsNothing);
    expect(find.text('添加记忆'), findsNothing);
    await _tap(tester, find.byTooltip('删除记忆'));
    await tap('取消');
    expect(memory.items, hasLength(1));
    await _tap(tester, find.byTooltip('删除记忆'));
    await tap('确认删除');
    expect(memory.items, isEmpty);
    expect(service.tests, isEmpty);
  });
  testWidgets('窄屏下关闭时可清空，清空只影响本账号个人记忆', (tester) async {
    tester.view.physicalSize = const Size(340, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = _Service();
    await service.memories.setEnabled(false);
    await service.memories.save(
      kind: AiMemoryKind.preference,
      topic: '格式',
      text: '先给结论',
    );
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    expect(find.text('偏好'), findsOneWidget);
    await _tap(tester, find.byTooltip('清空记忆'));
    expect(find.textContaining('不删除对话'), findsOneWidget);
    await _tap(tester, find.text('取消'));
    expect(service.memories.items, hasLength(1));
    await _tap(tester, find.byTooltip('清空记忆'));
    await _tap(tester, find.text('确认清空'));
    expect(service.memories.items, isEmpty);
    expect(service.memories.enabled, isFalse);
  });
  for (final disable in [true, false]) {
    testWidgets(
      disable ? '记忆解密失败仍可关闭，保留损坏提示和原记录' : '记忆解密失败可独立清空，取消不删除，清空不更改开关',
      (tester) async {
        final service = _Service();
        final memory = service.memories
          ..enabled = true
          ..damaged = true;
        await memory.save(kind: AiMemoryKind.goal, topic: '复习', text: '合成内容');
        await _mount(tester, service);
        await _tap(tester, find.text('个人记忆'));
        expect(find.text('记忆解密失败'), findsOneWidget);
        expect(find.text('还没有个人记忆'), findsNothing);
        expect(find.text('添加记忆'), findsNothing);
        if (disable) {
          await _tap(tester, find.text('关闭个人记忆'));
          expect(memory.enabled, isFalse);
          expect(memory.items, hasLength(1));
          expect(find.textContaining('个人记忆已关闭'), findsOneWidget);
          expect(find.textContaining('记忆解密失败'), findsOneWidget);
          expect(find.text('还没有个人记忆'), findsNothing);
          return;
        }
        await _tap(tester, find.text('清空记忆'));
        await _tap(tester, find.text('取消'));
        expect(memory.items, hasLength(1));
        await _tap(tester, find.text('清空记忆'));
        await _tap(tester, find.text('确认清空'));
        expect(memory.items, isEmpty);
        expect(memory.enabled, isTrue);
        expect(find.text('还没有个人记忆'), findsOneWidget);
      },
    );
  }
  testWidgets('记忆读取失败不展示底层错误，可重试；账号更换关闭旧编辑页', (tester) async {
    final service = _Service();
    service.memories
      ..enabled = true
      ..error = StateError('内部异常');
    await _mount(tester, service);
    await _tap(tester, find.text('个人记忆'));
    expect(find.textContaining('内部异常'), findsNothing);
    service.memories.error = null;
    await _tap(tester, find.text('重试'));
    await _tap(tester, find.text('添加记忆'));
    await _fill(tester, '主题', '旧账号草稿');
    await _mount(tester, _Service());
    expect(find.text('旧账号草稿'), findsNothing);
    expect(find.text('使用个人记忆'), findsNothing);
    expect(service.memories.items, isEmpty);
  });
}
