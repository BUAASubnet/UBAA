part of 'settings_test.dart';

Future<void> _edit(WidgetTester tester, _Service service) async {
  await _mount(tester, service);
  await _tap(tester, find.byTooltip('编辑服务').first);
}

void _consentTests() {
  for (final confirmed in [false, true]) {
    testWidgets('等价地址换模型直接保存，不改变原授权：$confirmed', (tester) async {
      final service = _Service()
        ..items.add(_second.copyWith(consentConfirmed: confirmed));
      await _edit(tester, service);
      expect(
        tester.widget<TextField>(_field('API 密钥')).controller!.text,
        isEmpty,
      );
      await _fill(tester, '服务地址', 'https://two.example.org/v1/');
      await _fill(tester, '模型名称', 'model-new');
      await _tap(tester, find.text('测试并保存'));
      final (saved, key) = service.saves.single;
      expect(key, isNull);
      expect(saved.model, 'model-new');
      expect(saved.consentConfirmed, confirmed);
      expect(saved.probe, service.result.record);
    });
  }

  testWidgets('改址需要新密钥，取消不保存，同意后启用新地址', (tester) async {
    final service = _Service()..items.add(_first);
    await _edit(tester, service);
    await _fill(tester, 'API 密钥', '原地址输入');
    await _fill(tester, '服务地址', 'https://other.example.org/v1');
    await _tap(tester, find.text('获取模型列表'));
    await _tap(tester, find.text('测试并保存'));
    expect(service.tests, isEmpty);
    expect(service.lists, isEmpty);
    expect(service.saves, isEmpty);
    await _fill(tester, 'API 密钥', '新地址输入');
    await _tap(tester, find.text('测试并保存'));
    expect(service.tests.single.$2, '新地址输入');
    expect(find.text('允许助手使用校园资料'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('https://other.example.org/v1'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('取消'));
    expect(service.saves, isEmpty);
    expect(find.text('连接测试通过'), findsOneWidget);
    // 已测过当前草稿后主按钮切为“保存”，再次提交不重复探测
    await _tap(tester, find.text('保存'));
    expect(service.tests, hasLength(1));
    await _tap(tester, find.text('同意并启用'));
    final (saved, key) = service.saves.single;
    expect(saved.id, _first.id);
    expect(saved.consentConfirmed, isTrue);
    expect(saved.probe, service.result.record);
    expect(key, '新地址输入');
  });

  testWidgets('保存外部 HTTP 服务时在授权确认弹窗提示明文传输风险', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _fill(tester, '服务地址', 'http://192.168.1.10:11434/v1');
    await _fill(tester, 'API 密钥', 'lan-key');
    await _fill(tester, '模型名称', 'qwen');
    await _tap(tester, find.text('测试并保存'));
    expect(find.text('允许助手使用校园资料'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('明文 HTTP'),
      ),
      findsOneWidget,
    );
    await _tap(tester, find.text('同意并启用'));
    expect(service.saves.single.$1.baseUrl, 'http://192.168.1.10:11434/v1');
    expect(service.saves.single.$2, 'lan-key');
  });
}
