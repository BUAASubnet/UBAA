part of 'settings_test.dart';

void _validationTests() {
  testWidgets('检测前拦截模型名和服务名中的已填 API 密钥，不能保存', (tester) async {
    final service = _Service()..items.add(_second);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    await _fill(tester, 'API 密钥', 'fixture-secret-key');
    await _fill(tester, '模型名称', 'fixture-secret-key');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests, isEmpty);
    expect(find.textContaining('API 密钥'), findsWidgets);
    await _tap(tester, find.text('保存'));
    expect(service.saves, isEmpty);
    await _fill(tester, '模型名称', 'model-b');
    await _tap(tester, find.text('高级选项'));
    await _fill(tester, '服务名称', 'fixture-secret-key');
    await _tap(tester, find.text('保存'));
    expect(service.saves, isEmpty);
    await _fill(tester, '服务名称', '新名称');
    await _tap(tester, find.text('保存'));
    expect(service.saves.single.$1.name, '新名称');
    expect(service.saves.single.$1.consentConfirmed, isTrue);
    expect(service.saves.single.$2, 'fixture-secret-key');
  });
  testWidgets('地址必须使用 HTTPS，不能夹带账号或查询参数', (tester) async {
    final service = _Service()..items.add(_first);
    await _mount(tester, service);
    await _tap(tester, find.byTooltip('编辑服务'));
    for (final url in [
      'http://one.example.org',
      'https://name@one.example.org',
      'https://one.example.org?key=demo',
    ]) {
      await _fill(tester, '服务地址', url);
      await _fill(tester, 'API 密钥', '合成输入');
      await _tap(tester, find.text('测试连接'));
      expect(find.textContaining('请输入 HTTPS'), findsOneWidget);
      await _tap(tester, find.text('保存'));
      expect(find.byType(AlertDialog), findsNothing);
    }
    expect(service.tests, isEmpty);
    expect(service.saves, isEmpty);
  });

  testWidgets('读取可重试，操作不重入，只显示安全的异常提示', (tester) async {
    final service = _Service()
      ..items.add(_second)
      ..loadError = const AiException('读取失败');
    await _mount(tester, service);
    expect(find.text('读取失败'), findsOneWidget);
    service.loadError = null;
    await _tap(tester, find.text('重试'));
    await _tap(tester, find.byTooltip('编辑服务'));
    service.pending = Completer<void>();
    await _tap(tester, find.text('测试连接'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    expect(service.saves, isEmpty);
    service.pending!.complete();
    await tester.pumpAndSettle();
    expect(service.tests, hasLength(1));
    service.testError = const AiException('请检查模型名称');
    await _fill(tester, '模型名称', 'model-d');
    expect(find.text('连接测试通过'), findsNothing);
    await _tap(tester, find.text('测试连接'));
    expect(find.text('请检查模型名称'), findsOneWidget);
    service.saveError = StateError('原始错误内容');
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('原始错误内容'), findsNothing);
    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(find.byType(AiSettingsPage, skipOffstage: false), findsOneWidget);
  });
}
