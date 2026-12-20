part of 'settings_test.dart';

Future<void> _mountSwitch(WidgetTester tester, _Service service) async {
  final shell = Scaffold(key: GlobalKey(), body: const AssistantSettingsCard());
  var enabled = false;
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: StatefulBuilder(
        builder: (_, rebuild) => AssistantControls(
          enabled: enabled,
          recipient: () async => service.items.firstOrNull?.name,
          clearLocalData: service.clearLocalData,
          setEnabled: (value) async => rebuild(() => enabled = value),
          child: enabled
              ? AssistantEntry(service: service, child: shell)
              : shell,
        ),
      ),
    ),
  );
  await _tap(tester, find.byKey(const ValueKey('assistant-switch')));
}

Future<void> _preset(WidgetTester tester, AiProviderPreset preset) async {
  await _tap(tester, find.byKey(const ValueKey('ai-preset')));
  final label = find.text(preset.label);
  if (label.evaluate().isEmpty) {
    final menu = find.byType(Scrollable).last;
    for (final delta in [-120.0, 120.0]) {
      try {
        await tester.scrollUntilVisible(label, delta, scrollable: menu);
        break;
      } on StateError {
        if (delta > 0) rethrow;
      }
    }
  }
  await _tap(tester, label.last);
}

void _setupTests() {
  testWidgets('首次开启直接选服务，保存时统一确认，进入聊天后用户主动发出首问', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _Service();
    await _mountSwitch(tester, service);
    expect(find.textContaining('接收方：尚未配置'), findsOneWidget);
    expect(find.byType(AssistantEntry), findsNothing);
    await _tap(tester, find.text('开启助手'));
    expect(find.byType(AiSetupPage), findsOneWidget);
    expect(find.byType(AiSettingsPage), findsNothing);
    expect(find.text('测试连接').hitTestable(), findsOneWidget);
    expect(find.text('测试可跳过直接保存；测试仅发送合成请求，不发送校园数据。'), findsOneWidget);
    expect(find.text('接口协议'), findsOneWidget);
    await _preset(tester, AiProviderPreset.deepSeek);
    expect(find.text('接口协议'), findsNothing);
    await _fill(tester, 'API 密钥', '合成输入');
    final secret = tester.widget<TextField>(_field('API 密钥'));
    expect(secret.obscureText, isTrue);
    expect(secret.enableSuggestions, isFalse);
    expect(secret.autocorrect, isFalse);
    await _tap(tester, find.byTooltip('显示密钥'));
    expect(tester.widget<TextField>(_field('API 密钥')).obscureText, isFalse);
    await _tap(tester, find.byTooltip('隐藏密钥'));
    await _tap(tester, find.text('保存'));
    final dialog = find.byType(AlertDialog);
    for (final label in [
      'api.deepseek.com',
      '允许助手使用校园资料',
      '课表、作业、成绩、日程、借阅、预约、财务、健康及文件内容',
      '当前对话上下文',
      '本机个人记忆和相关历史对话',
      '学校登录凭据不会发送给模型',
      '所有学校办理与日程修改操作均需你确认',
    ]) {
      expect(
        find.descendant(of: dialog, matching: find.textContaining(label)),
        findsOneWidget,
      );
    }
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('同意并启用'));
    final (draft, key) = service.saves.single;
    expect(draft.id, isEmpty);
    expect(draft.probe, isNull);
    expect(draft.dialect, AiDialect.deepSeek);
    expect(draft.model, 'deepseek-flash');
    expect(draft.consentConfirmed, isTrue);
    expect(key, '合成输入');
    expect(service.lists, isEmpty);
    expect(service.tests, isEmpty);
    expect(service.questions, isEmpty);
    expect(find.text('合成输入'), findsNothing);
    await tester.enterText(find.byType(TextField), '下一场考试前会到期的书还有几本？');
    await tester.pump();
    await _tap(tester, find.byTooltip('发送'));
    expect(service.questions.single, ('下一场考试前会到期的书还有几本？', service.items.first));
    expect(find.text('首问已收到'), findsOneWidget);
  });

  _setupNavigationTests();
  _setupLifetimeTests();
}

void _setupNavigationTests() {
  testWidgets('返回向导不建档不发问；已有接收方重新启用不进向导', (tester) async {
    final service = _Service();
    await _mountSwitch(tester, service);
    await _tap(tester, find.text('开启助手'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('启用校园助手'), findsOneWidget);
    expect(service.saves, isEmpty);
    await _tap(tester, find.byKey(const ValueKey('assistant-switch')));
    service.items.add(_first);
    await _tap(tester, find.byKey(const ValueKey('assistant-switch')));
    expect(find.textContaining('常用服务'), findsOneWidget);
    await _tap(tester, find.text('开启助手'));
    expect(find.byType(AiSetupPage), findsNothing);
    expect(find.text('模型服务'), findsOneWidget);
    expect(service.saves, isEmpty);
    expect(service.questions, isEmpty);
  });

  testWidgets('本机免密，未选模型也可取列表，选择后仍可手填', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _tap(tester, find.text('添加服务'));
    await _preset(tester, AiProviderPreset.llamaCpp);
    expect(service.lists, isEmpty);
    await _tap(tester, find.text('获取模型列表'));
    expect(service.lists.single.$1.model, isEmpty);
    expect(service.lists.single.$2, isNull);
    await _tap(tester, find.text('small-local'));
    expect(
      tester.widget<TextField>(_field('模型名称')).controller!.text,
      'small-local',
    );
    await _fill(tester, '模型名称', 'custom-alias');
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('取消'));
    expect(service.saves, isEmpty);
    await _tap(tester, find.text('保存'));
    await _tap(tester, find.text('同意并启用'));
    final (saved, key) = service.saves.single;
    expect(key, isNull);
    expect(saved.model, 'custom-alias');
    expect(saved.baseUrl, AiProviderPreset.llamaCpp.baseUrl);
    expect(saved.dialect, AiDialect.openAi);
  });
}

void _setupLifetimeTests() {
  testWidgets('向导中服务换绑立即取消探测，不能把草稿交给新服务', (tester) async {
    final former = _Service()..pending = Completer<void>();
    final next = _Service();
    final owner = ValueNotifier(former);
    addTearDown(owner.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => ValueListenableBuilder(
                    valueListenable: owner,
                    builder: (_, service, _) => AiSetupPage(service: service),
                  ),
                ),
              ),
              child: const Text('配置模型'),
            ),
          ),
        ),
      ),
    );
    await _tap(tester, find.text('配置模型'));
    await _preset(tester, AiProviderPreset.deepSeek);
    expect(find.text('接口协议'), findsNothing);
    await _fill(tester, 'API 密钥', '合成输入');
    await _tap(tester, find.text('测试连接'));
    owner.value = next;
    await tester.pumpAndSettle();
    expect(former.requests.single.isCancelled, isTrue);
    former.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(AiSetupPage), findsNothing);
    expect(next.tests, isEmpty);
    expect(next.saves, isEmpty);
    expect(former.saves, isEmpty);
  });
}
