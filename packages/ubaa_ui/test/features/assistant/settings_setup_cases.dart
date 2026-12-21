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
