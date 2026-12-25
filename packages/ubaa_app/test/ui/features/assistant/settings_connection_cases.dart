part of 'settings_test.dart';

void _connectionTests() {
  testWidgets('自定义先粘贴密钥再输入地址，逐栏提示后可修正，不因逐字编辑丢失输入', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _tap(tester, find.text('保存'));
    expect(find.textContaining('请输入 HTTP 或 HTTPS'), findsOneWidget);
    expect(find.text('请输入 API 密钥'), findsOneWidget);
    expect(find.text('请输入模型名称'), findsOneWidget);
    await _fill(tester, 'API 密钥', '合成输入');
    for (final url in ['https://', 'https://n', 'https://new.example.org/v1']) {
      await _fill(tester, '服务地址', url);
      expect(
        tester.widget<TextField>(_field('API 密钥')).controller!.text,
        '合成输入',
      );
    }
    await _fill(tester, '模型名称', 'model-c');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$2, '合成输入');
    expect(find.textContaining('流式输出 支持'), findsOneWidget);
    expect(find.textContaining('工具调用 支持'), findsOneWidget);
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并启用'));
    expect(service.saves.single.$1.name, 'new.example.org');
    expect(service.saves.single.$1.probe, service.result.record);
  });

  testWidgets('密钥支持一键粘贴，服务名称直接可见，获取模型列表页内展开选择且无示例模型按钮', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.getData') {
            return const <String, dynamic>{'text': '  pasted-secret-key  '};
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.deepSeek);
    expect(find.text('示例模型'), findsNothing);
    expect(_field('服务名称'), findsOneWidget);
    await _tap(tester, find.byTooltip('粘贴密钥'));
    expect(
      tester.widget<TextField>(_field('API 密钥')).controller!.text,
      'pasted-secret-key',
    );
    await _tap(tester, find.text('获取模型列表'));
    expect(find.text('选择模型'), findsNothing);
    expect(find.text('small-local'), findsOneWidget);
    expect(find.text('long-model-name'), findsOneWidget);
    await _tap(tester, find.text('long-model-name'));
    expect(
      tester.widget<TextField>(_field('模型名称')).controller!.text,
      'long-model-name',
    );
    expect(find.text('small-local'), findsNothing);
    expect(find.text('选择模型（2）'), findsOneWidget);
  });

  _modelRequestTests();
  _failureRecoveryTests();
}

void _modelRequestTests() {
  testWidgets('模型列表失败可手填，空列表不覆盖建议，不显示底层错误', (tester) async {
    final service = _Service()..listError = StateError('原始错误内容');
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.ollama);
    await _tap(tester, find.text('获取模型列表'));
    expect(find.textContaining('原始错误内容'), findsNothing);
    expect(find.textContaining('手动填写'), findsWidgets);
    service
      ..listError = null
      ..models = [];
    await _tap(tester, find.text('获取模型列表'));
    expect(find.textContaining('没有返回模型'), findsOneWidget);
    expect(
      tester.widget<TextField>(_field('模型名称')).controller!.text,
      AiProviderPreset.ollama.suggestedModels.first,
    );
    await _fill(tester, '模型名称', 'my-model');
    await _tap(tester, find.text('测试连接'));
    expect(service.tests.single.$1.model, 'my-model');
    expect(service.tests.single.$2, isNull);
  });

  testWidgets('列表可取消，编辑连接停止探测，返回即取消，不应用迟到的结果', (tester) async {
    final service = _Service()
      ..items.add(_second)
      ..pending = Completer<void>();
    await _edit(tester, service);
    await _tap(tester, find.text('获取模型列表'));
    await _tap(tester, find.text('取消获取'));
    expect(service.requests.single.isCancelled, isTrue);
    await _tap(tester, find.text('测试连接'));
    expect(service.requests.last.isCancelled, isFalse);
    await _fill(tester, '模型名称', 'other-alias');
    expect(service.requests.last.isCancelled, isTrue);
    await _tap(tester, find.text('测试连接'));
    await _tap(tester, find.text('取消测试'));
    expect(service.requests.last.isCancelled, isTrue);
    service.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('small-local'), findsNothing);
    expect(find.text('连接测试通过'), findsNothing);
    service.pending = Completer<void>();
    await _tap(tester, find.text('测试连接'));
    await _tap(tester, find.byTooltip('关闭'));
    expect(service.requests.last.isCancelled, isTrue);
    service.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AiSettingsPage), findsOneWidget);
    expect(service.saves, isEmpty);
  });
}

void _failureRecoveryTests() {
  testWidgets('探测失败只显示固定提示，重选服务商后不沿用密钥或能力', (tester) async {
    final service = _Service()..testError = StateError('不得回显的响应');
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.deepSeek);
    await _fill(tester, 'API 密钥', '示例密钥甲');
    await _tap(tester, find.text('测试连接'));
    expect(find.textContaining('不得回显的响应'), findsNothing);
    expect(find.textContaining('请检查地址、模型名称和网络'), findsOneWidget);
    service.testError = null;
    await _tap(tester, find.text('测试连接'));
    expect(find.text('连接测试通过'), findsOneWidget);
    await _preset(tester, AiProviderPreset.moonshot);
    expect(find.text('连接测试通过'), findsNothing);
    expect(
      tester.widget<TextField>(_field('API 密钥')).controller!.text,
      isEmpty,
    );
    await _tap(tester, find.text('获取模型列表'));
    expect(service.lists, isEmpty);
    await _fill(tester, 'API 密钥', '示例密钥乙');
    service.listError = const AiException('此服务不支持查询模型列表。');
    await _tap(tester, find.text('获取模型列表'));
    expect(find.textContaining('此服务不支持查询模型列表'), findsOneWidget);
    expect(service.lists.single.$2, '示例密钥乙');
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并启用'));
    final draft = service.saves.single.$1;
    expect(draft.baseUrl, AiProviderPreset.moonshot.baseUrl);
    expect(draft.dialect, AiDialect.auto);
    expect(draft.probe, isNull);
  });

  testWidgets('刚启用时关闭总开关，列表迟到后不显示模型、不进入聊天', (tester) async {
    final service = _Service()..pending = Completer<void>();
    await _mountSwitch(tester, service);
    await _tap(tester, find.text('开启助手'));
    await _preset(tester, AiProviderPreset.ollama);
    await _tap(tester, find.text('获取模型列表'));
    final controls = tester.widget<AssistantControls>(
      find.byType(AssistantControls, skipOffstage: false),
    );
    await controls.setEnabled(false);
    await tester.pumpAndSettle();
    expect(service.requests.single.isCancelled, isTrue);
    service.pending!.completeError(StateError('不应显示的响应'));
    await tester.pumpAndSettle();
    expect(find.byType(AssistantEntry, skipOffstage: false), findsNothing);
    expect(find.byType(AiSetupPage, skipOffstage: false), findsNothing);
    expect(find.textContaining('不应显示的响应'), findsNothing);
    expect(find.text('启用校园助手'), findsOneWidget);
    expect(service.saves, isEmpty);
    expect(service.questions, isEmpty);
  });

  testWidgets('可在模型配置的高级选项中设置低中高思考强度并在列表展示非默认标签', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.deepSeek);
    await _fill(tester, 'API 密钥', '示例密钥甲');
    await _tap(tester, find.text('高级选项'));
    await _tap(tester, find.text('高'));
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并启用'));
    expect(service.saves.single.$1.reasoningEffort, AiReasoningEffort.high);
    expect(find.text('思考 · 高'), findsOneWidget);

    await _tap(tester, find.byTooltip('编辑服务'));
    await _tap(tester, find.text('高级选项'));
    await _tap(tester, find.text('默认'));
    await _tap(tester, find.text('保存'));
    expect(service.saves.last.$1.reasoningEffort, AiReasoningEffort.auto);
    expect(find.text('思考 · 高'), findsNothing);
  });

  testWidgets('协议支持单选且保留自动探测，移除了海外官方快捷芯片，窄屏底部双按钮等高', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));

    // 不再展示海外官方快捷芯片
    for (final removed in ['OpenAI', 'Claude', 'Gemini', 'OpenRouter']) {
      expect(find.widgetWithText(ActionChip, removed), findsNothing);
    }

    // 底部测试连接与保存按钮等高对齐
    final testButton = find.ancestor(
      of: find.text('测试连接'),
      matching: find.byType(OutlinedButton),
    );
    final saveButton = find.ancestor(
      of: find.text('保存'),
      matching: find.byType(FilledButton),
    );
    expect(
      tester.getRect(testButton).height,
      equals(tester.getRect(saveButton).height),
    );

    // 默认选中自动探测，可切换为指定协议并保存
    expect(find.text('自动探测'), findsOneWidget);
    await _fill(tester, '服务地址', 'https://relay.example.org/v1');
    await _tap(tester, find.text('Anthropic Messages'));
    await _fill(tester, 'API 密钥', 'relay-key');
    await _fill(tester, '模型名称', 'claude-sonnet');
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并启用'));

    expect(service.saves.single.$1.protocol, AiProtocol.anthropic);
    expect(service.saves.single.$1.protocolLocked, isTrue);

    // 重新编辑可切回自动探测
    await _tap(tester, find.byTooltip('编辑服务'));
    await _tap(tester, find.text('自动探测'));
    await _tap(tester, find.text('保存'));
    expect(service.saves.last.$1.protocolLocked, isFalse);
  });
}
