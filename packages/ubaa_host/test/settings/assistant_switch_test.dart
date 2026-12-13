import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ai_endpoint.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/phase_home.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show LocalAccountStore, SecureLocalAccountStore;
import 'package:ubaa_platform/shared_accounts.dart'
    show AiProfile, AiProfileStore;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  _firstQuestionTests();
  _recipientTests();
  testWidgets('普通设置独立提供助手开关和清理，首次启用需确认，启停保留原外壳', (tester) async {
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
      await tester.tap(find.text('清除本机 AI 数据'));
      await tester.pumpAndSettle();
      expect(find.text('确认清除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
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
      expect(find.byKey(const ValueKey('ai-preset')), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(await session.assistant!.profiles(), isEmpty);
      expect(find.byType(AssistantEntry), findsOneWidget);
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
      expect(find.text('清除本机 AI 数据'), findsOneWidget);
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
    expect(profile.permissions, isNull);
    expect(profile.model, AiProviderPreset.deepSeek.suggestedModels.first);
    return (
      streaming: false,
      nonStreaming: true,
      tools: true,
      structuredOutput: null,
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
  bool sensitiveInput(String text) => text.contains('合成密钥');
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
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) {
    expect(conversationId, 'fixture-thread');
    questions.add((prompt, expectedProfile, tools?.readOnly));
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
      await _tap(tester, find.byKey(const ValueKey('ai-preset')));
      final preset = AiProviderPreset.deepSeek;
      await _tap(tester, find.text(preset.label).last);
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
      await _tap(tester, find.text('同意并进入聊天'));
      final example = find.text('下一场考试前会到期的书还有几本？');
      await _tap(tester, example);
      expect(offline.questions, isEmpty);
      expect(find.text('合成密钥'), findsNothing);
      await _tap(tester, find.byTooltip('发送'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('已收到首问').evaluate().isNotEmpty,
      );
      final (prompt, profile, readOnly) = offline.questions.single;
      expect(readOnly, isTrue);
      expect(prompt, '下一场考试前会到期的书还有几本？');
      expect(profile.id, isNotEmpty);
      expect(profile.baseUrl, preset.baseUrl);
      expect(profile.model, preset.suggestedModels.first);
      expect(profile.dialect, preset.dialect);
      expect(profile.probe?.nonStreaming, isTrue);
      expect(offline.probes, 1);
      expect(profile.permissions!.categories, const {
        AiDataCategory.calendar,
        AiDataCategory.loans,
        AiDataCategory.venues,
        AiDataCategory.agenda,
      });
      expect(
        profile.automatic || profile.campusAccess || profile.fullAccess,
        isFalse,
      );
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
        () => find.textContaining('接收方：DeepSeek').evaluate().isNotEmpty,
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

void _recipientTests() {
  testWidgets('从云端预设换到本机，重读确认接收方、密钥、两类授权和能力记录全部隔离', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final store = AiProfileStore.fromSnapshot(
        accounts,
        (await accounts.capture())!,
      );
      await store.setAssistantEnabled(false);
      const preset = AiProviderPreset.deepSeek;
      await store.save(
        AiProfile(
          id: '',
          name: preset.label,
          baseUrl: preset.baseUrl,
          model: preset.suggestedModels.first,
          dialect: preset.dialect,
          apiKey: '合成密钥',
          fullAccess: true,
          permissions: AiProfilePermissions(
            categories: aiTaskCategories,
            automatic: true,
          ),
          probe: (
            streaming: false,
            tools: true,
            nonStreaming: true,
            structuredOutput: null,
          ),
        ),
      );
      final previous = (await store.load()).single;
      final offline = await _enableOffline(tester, accounts);
      expect(find.text('连接第一个模型'), findsNothing);
      await _tap(tester, find.text('模型服务'));
      await _tap(tester, find.byTooltip('编辑服务'));
      await _tap(tester, find.byKey(const ValueKey('ai-preset')));
      const local = AiProviderPreset.ollama;
      await _tap(tester, find.text(local.label).last);
      await _tap(tester, find.text('保存'));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining(local.baseUrl),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('原有权限会重置'), findsOneWidget);
      await _tap(tester, find.text('同意并保存'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('编辑服务').evaluate().isEmpty,
      );
      final current = (await store.load()).single;
      expect(current.id, isNot(previous.id));
      expect(current.apiKey.isEmpty, isTrue);
      expect(current.baseUrl, local.baseUrl);
      expect(current.fullAccess || current.campusAccess, isFalse);
      expect(current.permissions, isNull);
      expect(current.probe, isNull);
      expect(current.name, local.label);
      expect(offline.questions, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
