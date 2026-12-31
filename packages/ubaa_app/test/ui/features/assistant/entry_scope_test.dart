import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_app/src/services/assistant_failure.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat_session.dart';
import 'package:ubaa_app/src/ui/features/assistant/controls.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';
import 'package:ubaa_app/src/ui/features/assistant/memories.dart';
import 'package:ubaa_app/src/ui/features/assistant/settings.dart';
import 'package:ubaa_app/src/ui/theme.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiError, BridgeAiFailure, ProviderIssue;

import 'chat/harness.dart';

Future<void> _mount(
  WidgetTester tester,
  ChatTestService? service, {
  int generation = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: service == null
          ? const Scaffold(body: Text('普通首页'))
          : AssistantEntry(
              key: ValueKey(generation),
              service: service,
              child: Scaffold(
                body: Column(
                  children: [
                    Builder(
                      builder: (context) =>
                          AssistantEntry.headerButton(context) ??
                          const SizedBox.shrink(),
                    ),
                    Builder(
                      builder: (context) => TextButton(
                        onPressed: () => AssistantEntry.openSettings(context),
                        child: const Text('模型服务'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final enabled in [false, true]) {
    testWidgets('普通设置在助手${enabled ? '开启' : '关闭'}时不提供清除数据按钮，开启时并列提供模型服务和个人记忆', (
      tester,
    ) async {
      final service = ChatTestService();
      const content = Scaffold(body: AssistantSettingsCard());
      await tester.pumpWidget(
        MaterialApp(
          home: AssistantControls(
            enabled: enabled,
            setEnabled: (_) async => fail('不应切换助手'),
            recipient: () async => fail('不应加载接收方'),
            child: enabled
                ? AssistantEntry(service: service, child: content)
                : content,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('清除本机 AI 数据'), findsNothing);
      expect(find.text('模型服务'), enabled ? findsOneWidget : findsNothing);
      expect(find.text('个人记忆'), enabled ? findsOneWidget : findsNothing);
      if (enabled) {
        await tapChatText(tester, '个人记忆');
        expect(find.byType(AiMemoriesPage), findsOneWidget);
        expect(find.byType(AiSettingsPage), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(AssistantSettingsCard), findsOneWidget);
      }
    });
  }

  for (final phone in [true, false]) {
    testWidgets('${phone ? '手机' : '桌面'}全屏进入，重认证保留聊天页和草稿，新提问只用新服务', (
      tester,
    ) async {
      if (phone) {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
      }
      final old = ChatTestService();
      final next = ChatTestService();
      await _mount(tester, old);
      await pressChatButton(tester, '打开 UBAA 助手');
      final page = find.byType(AiChatPage);
      final state = tester.state(page);
      expect(tester.getTopLeft(find.byType(AppBar)).dy, lessThan(30));
      await tester.enterText(chatInput, '未发出的草稿');
      await _mount(tester, next);
      expect(tester.state(page), same(state));
      expect(tester.widget<AiChatPage>(page).service, same(next));
      expect(tester.widget<TextField>(chatInput).controller!.text, '未发出的草稿');
      await tester.tap(find.byTooltip('发送'));
      await tester.pump();
      expect(next.prompts, ['未发出的草稿']);
      expect(old.prompts, isEmpty);
      await replyToChat(tester, next, '回复');
    });
  }

  testWidgets('重认证关闭待确认的操作，旧流停止且不会用新服务重新发送', (tester) async {
    final old = ChatTestService();
    final next = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '完成复习');
    bool? review;
    old.lastTools!.onTask(
      AiTaskApproval(
        '完成复习',
        '复习',
        (value) => review = value,
        accept: '确认标为已完成',
        reject: '拒绝',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('确认标为已完成'), findsOneWidget);
    await _mount(tester, next);
    expect(find.text('确认标为已完成'), findsNothing);
    expect(review, isNull);
    expect(old.output.hasListener, isFalse);
    expect(next.prompts, isEmpty);
    expect(
      tester.widget<AiChatPage>(find.byType(AiChatPage)).service,
      same(next),
    );
  });

  testWidgets('聊天内打开的设置也热切服务，关闭旧编辑器及其删除确认', (tester) async {
    final old = ChatTestService();
    final next = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '模型服务');
    final settings = find.byType(AiSettingsPage);
    final original = tester.state(settings);
    await pressChatButton(tester, '编辑服务');
    await tester.scrollUntilVisible(
      find.text('删除服务'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(find.text('删除服务'));
    await tester.pumpAndSettle();
    await tapChatText(tester, '删除服务');
    expect(find.text('确认删除'), findsOneWidget);
    await _mount(tester, next);
    expect(find.text('确认删除'), findsNothing);
    expect(tester.state(settings), same(original));
    expect(tester.widget<AiSettingsPage>(settings).service, same(next));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      tester.widget<AiChatPage>(find.byType(AiChatPage)).service,
      same(next),
    );
  });

  testWidgets('重认证关闭旧的删除确认，模型设置原页换用新服务', (tester) async {
    final old = ChatTestService();
    final next = ChatTestService()..items = [secondaryProfile];
    await _mount(tester, old);
    await tapChatText(tester, '模型服务');
    final page = find.byType(AiSettingsPage);
    final state = tester.state(page);
    await pressChatButton(tester, '编辑服务');
    await tester.scrollUntilVisible(
      find.text('删除服务'),
      240,
      scrollable: find
          .descendant(
            of: find.byType(Dialog),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(find.text('删除服务'));
    await tester.pumpAndSettle();
    await tapChatText(tester, '删除服务');
    expect(find.text('确认删除'), findsOneWidget);
    await _mount(tester, next);
    expect(find.text('确认删除'), findsNothing);
    expect(tester.state(page), same(state));
    expect(tester.widget<AiSettingsPage>(page).service, same(next));
  });

  testWidgets('作用域终止同时移除聊天、下级设置和确认框，保留无关路由', (tester) async {
    final old = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '模型服务');
    await pressChatButton(tester, '编辑服务');
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    nav.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('普通业务页'))),
    );
    await tester.pumpAndSettle();
    await _mount(tester, null);
    expect(find.text('普通业务页'), findsOneWidget);
    nav.pop();
    await tester.pumpAndSettle();
    expect(find.text('普通首页'), findsOneWidget);
    expect(nav.canPop(), isFalse);
  });

  testWidgets('换号或同名重登移除旧记忆页和聊天页，同时取消后台运行中的旧会话', (tester) async {
    final old = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '后台查课表');
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(old.output.hasListener, isTrue);
    await _mount(tester, ChatTestService(), generation: 2);
    expect(old.output.hasListener, isFalse);
    expect(find.byType(AiChatPage, skipOffstage: false), findsNothing);
    expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);
    expect(find.text('AI 助手'), findsOneWidget);
  });

  testWidgets('换号或同名重登移除旧记忆页和聊天页，不向新账号交付旧页面', (tester) async {
    final old = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '个人记忆');
    expect(find.byType(AiMemoriesPage), findsOneWidget);
    expect(find.byType(AiSettingsPage, skipOffstage: false), findsNothing);
    expect(find.byType(AiChatPage, skipOffstage: false), findsOneWidget);
    await _mount(tester, ChatTestService(), generation: 2);
    expect(find.byType(AiMemoriesPage, skipOffstage: false), findsNothing);
    expect(find.byType(AiChatPage, skipOffstage: false), findsNothing);
    expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);
  });

  testWidgets('顶栏胶囊实时反映回复中与待确认状态', (tester) async {
    final service = ChatTestService();
    await _mount(tester, service);
    expect(find.text('AI 助手'), findsOneWidget);

    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '预约研讨室');
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.text('回复中'), findsOneWidget);

    service.lastTools!.onTask(
      AiTaskApproval('预约研讨室', '确认预约', (_) {}, accept: '确认预约', reject: '取消'),
    );
    await tester.pump();
    expect(find.text('待确认'), findsOneWidget);
    expect(find.byTooltip('UBAA 助手等待确认'), findsOneWidget);

    await service.output.close();
    await tester.pump();
  });

  test(
    'AssistantChatSession 经由权威错误映射与 HostTelemetryRecorder.assistantTurn 上报',
    () async {
      final sink = MockTelemetryClient();
      final recorder = HostTelemetryRecorder(LocalDiagnostics())..connect(sink);
      final service = _TelemetryAiService();
      final session = AssistantChatSession(
        service,
        onTurnFinished: ({required elapsed, required empty, error}) {
          if (error != null &&
              assistantFailurePhase(error) == AiPhase.cancelled) {
            return;
          }
          recorder.assistantTurn(
            elapsed,
            empty: empty,
            error: error == null ? null : mapAssistantError(error),
          );
        },
      );
      addTearDown(session.dispose);
      const profile = AiModelProfile(
        id: 'p1',
        name: 'fixture',
        model: 'fixture-model',
        baseUrl: 'https://example.invalid',
      );

      Future<void> runStream(Stream<String> Function() factory) async {
        final done = Completer<void>();
        void onNotify() {
          if (!session.busy && !done.isCompleted) done.complete();
        }

        session.addListener(onNotify);
        service.nextStream = factory;
        try {
          await session.startTurn(profile, 'hi', const [], hasTaskLogin: false);
          await done.future;
        } finally {
          session.removeListener(onNotify);
        }
      }

      // 成功
      await runStream(() => Stream.fromIterable(['你好']));
      expect(sink.records.map((r) => r.name), [
        'feature_loaded',
        'assistant_turn',
      ]);
      expect(sink.records.first.properties['result'], 'success');
      sink.reset();

      // 空回复
      await runStream(() => const Stream<String>.empty());
      expect(sink.records.map((r) => r.name), [
        'feature_loaded',
        'assistant_turn',
      ]);
      expect(sink.records.first.properties['result'], 'empty');
      sink.reset();

      // ProviderIssue 映射校验（authentication 不误报校园 authentication_required）
      for (final (error, expectedCode) in [
        (
          const BridgeAiError(
            failure: BridgeAiFailure.authentication,
            providerIssue: ProviderIssue.authentication,
          ),
          'permission_denied',
        ),
        (
          const BridgeAiError(
            failure: BridgeAiFailure.unavailable,
            providerIssue: ProviderIssue.transport,
          ),
          'network_error',
        ),
        (
          const BridgeAiError(
            failure: BridgeAiFailure.rateLimited,
            providerIssue: ProviderIssue.rateLimited,
          ),
          'upstream_unavailable',
        ),
        (
          const BridgeAiError(
            failure: BridgeAiFailure.invalidResponse,
            providerIssue: ProviderIssue.invalidResponse,
          ),
          'parse_error',
        ),
      ]) {
        await runStream(() => Stream<String>.error(error));
        final failed = sink.records.singleWhere(
          (r) => r.name == 'feature_failed',
        );
        expect(failed.properties['error_code'], expectedCode);
        expect(sink.records.last.name, 'assistant_turn');
        sink.reset();
      }

      // ProviderIssue.cancelled 与主动 stop() 均零上报
      await runStream(
        () => Stream<String>.error(
          const BridgeAiError(
            failure: BridgeAiFailure.cancelled,
            providerIssue: ProviderIssue.cancelled,
          ),
        ),
      );
      expect(sink.records, isEmpty);

      final pending = StreamController<String>();
      service.nextStream = () => pending.stream;
      await session.startTurn(profile, 'hi', const [], hasTaskLogin: false);
      await session.stop();
      await pending.close();
      expect(sink.records, isEmpty);

      // createConversation 本地失败不计入 assistant_turn 耗时
      session.reset();
      service.createError = StateError('history db unavailable');
      await runStream(() => Stream.fromIterable(['never']));
      expect(sink.records, isEmpty);
    },
  );
}

class _TelemetryAiService extends Fake implements AiService {
  Stream<String> Function() nextStream = () => const Stream<String>.empty();
  Object? createError;

  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    if (createError case final error?) throw error;
    return 'conv-1';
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
  }) => nextStream();
}
