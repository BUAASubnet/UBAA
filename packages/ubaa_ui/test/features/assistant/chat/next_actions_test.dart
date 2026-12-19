import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ai_endpoint.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/features/assistant/assistant_shell.dart';

import 'harness.dart';

class _SwitchingService extends ChatTestService {
  final selecting = Completer<void>();

  @override
  Future<void> select(String id) async {
    await selecting.future;
    await super.select(id);
  }
}

Future<void> _open(
  WidgetTester tester,
  ChatTestService service, {
  AssistantShell? device,
  VoidCallback? open,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AssistantEntry(
        service: service,
        device: () =>
            device ??
            (open == null
                ? null
                : AssistantShell(current: () => true, feature: (_) => open())),
        child: Scaffold(body: Builder(builder: AssistantEntry.home)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await pressChatButton(tester, '打开 UBAA 助手');
}

void main() {
  testWidgets('切换模型时不能向旧服务发送，切换完成保留待发草稿', (tester) async {
    final service = _SwitchingService();
    await _open(tester, service);
    await tester.enterText(chatInput, '保留这条草稿');
    await pressChatButton(tester, '切换模型');
    await tester.tap(find.text('备用服务 · model-b'));
    await tester.pump();
    await tester.pump(kThemeAnimationDuration);
    expect(find.byTooltip('发送').hitTestable(), findsNothing);
    service.selecting.complete();
    await tester.pumpAndSettle();
    expect(find.text('保留这条草稿'), findsOneWidget);
    expect(find.text('备用服务 · model-b'), findsOneWidget);
    expect(service.prompts, isEmpty);
    await pressChatButton(tester, '发送');
    expect(service.prompts, ['保留这条草稿']);
    await replyToChat(tester, service, '已收到');
  });

  testWidgets('组合暂不支持时用户可自行选原业务页，不用模型或错误文字猜目标', (tester) async {
    final service = ChatTestService()
      ..sendError = const AiException('无法处理这项组合');
    var opened = 0;
    await _open(tester, service, open: () => opened++);
    await askChat(tester, '核对考试和选课');
    await tester.pumpAndSettle();
    await tapChatText(tester, '去原页办理');
    await tapChatText(tester, FeatureId.bykc.title);
    expect(opened, 1);
    expect(service.prompts, hasLength(1));
    expect(find.byType(AiChatPage), findsNothing);
  });

  testWidgets('预约结果未知跳转宿主原业务页，不另发聊天和订单', (tester) async {
    final service = ChatTestService();
    final opened = <FeatureId>[];
    await _open(
      tester,
      service,
      device: AssistantShell(current: () => true, feature: opened.add),
    );
    await askChat(tester, '预约研讨室');
    final emit = service.lastTools!.onTask;
    emit(
      AiLedgerReceipt(
        BigInt.one,
        'book_or_cancel_space',
        '研讨室',
        AiLedgerState.uncertain,
        null,
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.unknown));
    await service.output.close();
    await tester.pumpAndSettle();
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(opened, isEmpty);
    await tapChatText(tester, '核对状态');
    expect(opened, [FeatureId.cgyy]);
    expect(service.prompts, ['预约研讨室']);
  });

  testWidgets('业务回执未知只选原页核对，不提供重试或复制为临时对话', (tester) async {
    final service = ChatTestService();
    var opened = 0;
    await _open(tester, service, open: () => opened++);
    await askChat(tester, '报名');
    service.lastTools!.onTask(
      AiLedgerReceipt(
        BigInt.one,
        'manage_boya',
        '报名',
        AiLedgerState.uncertain,
        null,
      ),
    );
    await pressChatButton(tester, '停止生成');
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(find.text('改用临时对话'), findsNothing);
    await tapChatText(tester, '核对状态');
    await tapChatText(tester, FeatureId.bykc.title);
    expect(opened, 1);
    expect(service.prompts, ['报名']);
  });

  testWidgets('统一逐笔确认无自动办理提示，改写示例按新意图发起，切换后显示当前模型', (tester) async {
    final service = ChatTestService()
      ..items = [
        AiModelProfile(
          consentConfirmed: true,
          id: 'flash',
          name: '日常',
          baseUrl: AiProviderPreset.deepSeek.baseUrl,
          model: 'deepseek-flash',
        ),
        secondaryProfile,
      ];
    await _open(tester, service);
    expect(find.text('自动办理 · 单本续借'), findsNothing);
    await tapChatText(tester, '查明天的课表和考试');
    await askChat(tester, '查借阅后再选择是否续借');
    expect(service.lastTools!.readOnly, isFalse);
    expect(find.text('自动办理 · 单本续借'), findsNothing);
    await replyToChat(tester, service, '说明');
    await pressChatButton(tester, '切换模型');
    await tapChatText(tester, '备用服务 · model-b');
    expect(find.text('自动办理 · 单本续借'), findsNothing);
    expect(find.text('备用服务 · model-b'), findsOneWidget);
    expect(service.prompts, hasLength(1));
  });
}
