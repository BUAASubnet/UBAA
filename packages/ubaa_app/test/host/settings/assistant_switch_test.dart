import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/phase_home.dart';
import 'package:ubaa_app/platform.dart' show LocalAccountStore;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  _firstQuestionTests();
  testWidgets('普通设置独立提供助手开关，首次启用需确认，启停保留原外壳', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: await savedAccounts(),
          initialDestination: UiDestination.settings,
        ),
      );
      final shell = find.byType(UbaaMainShell);
      await pumpRecoveryUntil(tester, () => shell.evaluate().isNotEmpty);
      final initial = tester.state(shell);
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      final client = session.activeClient;
      final toggle = find.byKey(const ValueKey('assistant-switch'));
      expect(find.text('校园助手'), findsOneWidget);
      expect(find.byType(AssistantEntry), findsNothing);
      expect(find.text('模型服务'), findsNothing);
      expect(find.text('个人记忆'), findsNothing);
      expect(find.text('清除本机 AI 数据'), findsNothing);
      expect(session.assistant, isNull);
      await tester.tap(toggle);
      await pumpRecoveryUntil(
        tester,
        () => find.text('开启助手').evaluate().isNotEmpty,
      );
      expect(find.textContaining('接收方：尚未配置'), findsOneWidget);
      expect(session.assistant, isNull);
      await tester.tap(find.text('开启助手'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('连接第一个模型').evaluate().isNotEmpty,
      );
      expect(
        find.byKey(const ValueKey('ai-protocol-selector')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(await session.assistant!.profiles(), isEmpty);
      expect(find.byType(AssistantEntry), findsOneWidget);
      expect(find.text('模型服务'), findsOneWidget);
      expect(find.text('个人记忆'), findsOneWidget);
      expect(find.text('清除本机 AI 数据'), findsNothing);
      expect(tester.state(shell), same(initial));
      await tester.tap(toggle);
      await pumpRecoveryUntil(
        tester,
        () => find.byType(AssistantEntry).evaluate().isEmpty,
      );
      expect(session.assistant, isNull);
      expect(session.activeClient, same(client));
      expect(tester.state(shell), same(initial));
      expect(find.text('模型服务'), findsNothing);
      expect(find.text('个人记忆'), findsNothing);
      expect(find.text('清除本机 AI 数据'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

/// 保留账号的正式配置读写，只有输入检测、历史和模型请求使用离线替身。
class _OfflineAssistant extends Fake implements AiService {
  _OfflineAssistant(this.account);
  final AiService account;
  final questions = <(String, AiModelProfile, bool?)>[];
  int probes = 0;

  @override
  Future<AiCapabilities> test(
    AiModelProfile profile,
    String? apiKey, {
    AiRequestCancellation? cancellation,
  }) async {
    probes++;
    expect(profile.id, isEmpty);
    expect(profile.model, 'deepseek-flash');
    return (
      protocol: AiProtocol.openAiResponses,
      streaming: AiSupport.unsupported,
      vision: AiSupport.unknown,
      reasoning: AiSupport.unknown,
      nonStreaming: true,
      tools: AiSupport.supported,
      streamIssue: '流式请求失败，普通请求成功。',
      toolIssue: null,
    );
  }

  @override
  AiMemoryService get memories => account.memories;
  @override
  Future<List<AiModelProfile>> profiles() => account.profiles();
  @override
  Future<void> save(AiModelProfile profile, String? apiKey) =>
      account.save(profile, apiKey);
  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    expect(serviceId, (await profiles()).single.id);
    return 'fixture-thread';
  }

  @override
  Stream<String> chat(
    String prompt, {
    List<AiImageAttachment> images = const [],
    List<BhpanLocalFile> files = const [],
    bool webSearch = true,
    required AiModelProfile expectedProfile,
    required String conversationId,
    required AiTurnTools tools,
  }) {
    expect(conversationId, 'fixture-thread');
    questions.add((prompt, expectedProfile, tools.readOnly));
    return Stream.value('已收到首问');
  }
}

void _firstQuestionTests() {
  testWidgets('首次启用选预设，测试后保存普通模式，首问只发一次，重新开启保留档案', (tester) async {
    await tester.runAsync(() async {
      final offline = await _enableOffline(tester, await savedAccounts());
      final session = tester
          .widget<HostPhaseHome>(
            find.byType(HostPhaseHome, skipOffstage: false),
          )
          .session;
      final toggle = find.byKey(const ValueKey('assistant-switch'));
      final addressField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '服务地址',
      );
      await tester.enterText(addressField, 'https://api.deepseek.com');
      final modelField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '模型名称',
      );
      await tester.enterText(modelField, 'deepseek-flash');
      final key = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'API 密钥',
      );
      await tester.enterText(key, '合成密钥');
      expect(offline.probes, 0);
      await _tap(tester, find.text('测试连接'));
      await pumpRecoveryUntil(
        tester,
        () => find.textContaining('已切换为普通模式').evaluate().isNotEmpty,
      );
      expect(await offline.profiles(), isEmpty);
      await _tap(tester, find.text('保存'));
      await _tap(tester, find.text('同意并启用'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(TextField).evaluate().isNotEmpty,
      );
      expect(find.text('下一场考试前会到期的书还有几本？'), findsNothing);
      await tester.enterText(find.byType(TextField), '明天有什么课？');
      await tester.pump();
      expect(offline.questions, isEmpty);
      expect(find.text('合成密钥'), findsNothing);
      await _tap(tester, find.byTooltip('发送'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('已收到首问').evaluate().isNotEmpty,
      );
      final (prompt, profile, readOnly) = offline.questions.single;
      expect(readOnly, isFalse);
      expect(prompt, '明天有什么课？');
      expect(profile.id, isNotEmpty);
      expect(profile.baseUrl, 'https://api.deepseek.com');
      expect(profile.model, 'deepseek-flash');
      expect(profile.protocol, AiProtocol.openAiResponses);
      expect(profile.probe?.nonStreaming, isTrue);
      expect(offline.probes, 1);
      expect(profile.consentConfirmed, isTrue);
      await tester.tap(find.byTooltip('返回'));
      await _tap(tester, toggle);
      await pumpRecoveryUntil(
        tester,
        () =>
            session.assistant == null &&
            tester.widget<SwitchListTile>(toggle).onChanged != null,
      );
      expect(find.byType(AssistantEntry), findsNothing);
      await _tap(tester, toggle);
      await pumpRecoveryUntil(
        tester,
        () => find.textContaining('接收方：api.deepseek.com').evaluate().isNotEmpty,
      );
      await _tap(tester, find.text('开启助手'));
      await pumpRecoveryUntil(tester, () => session.assistant != null);
      expect(find.text('连接第一个模型'), findsNothing);
      final restored = (await session.assistant!.profiles()).single;
      expect(restored.matchesTask(profile), isTrue);
      expect(restored.probe, profile.probe);
      expect(offline.questions, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    });
  });
}

Future<void> _tap(WidgetTester tester, Finder item) async {
  await pumpRecoveryUntil(tester, () => item.evaluate().isNotEmpty);
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pump();
}

Future<_OfflineAssistant> _enableOffline(
  WidgetTester tester,
  LocalAccountStore accounts,
) async {
  await tester.pumpWidget(
    buildTestHost(
      backend: FakeBridgeAdapter(),
      localAccountStore: accounts,
      initialDestination: UiDestination.settings,
    ),
  );
  final toggle = find.byKey(const ValueKey('assistant-switch'));
  await pumpRecoveryUntil(tester, () => toggle.evaluate().isNotEmpty);
  final session = tester
      .widget<HostPhaseHome>(find.byType(HostPhaseHome))
      .session;
  final published = session.assistantListenable as ValueNotifier<AiService?>;
  late final _OfflineAssistant offline;
  // 仅替换本次启用后交给入口的服务；关闭和再次启用仍由宿主管理。
  void intercept() {
    final account = published.value;
    if (account == null) return;
    published.removeListener(intercept);
    offline = _OfflineAssistant(account);
    published.value = offline;
  }

  published.addListener(intercept);
  await _tap(tester, toggle);
  await _tap(tester, find.text('开启助手'));
  await pumpRecoveryUntil(tester, () => session.assistant != null);
  expect(session.assistant, same(offline));
  return offline;
}
