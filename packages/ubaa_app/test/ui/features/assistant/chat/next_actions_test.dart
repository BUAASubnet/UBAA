import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';
import 'package:ubaa_app/src/ui/features/assistant/assistant_shell.dart';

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
  testWidgets('通过模型服务切换模型时保留待发草稿，对话框不展示模型或供应商名称', (tester) async {
    final service = _SwitchingService();
    await _open(tester, service);
    expect(find.text('model-a'), findsNothing);
    expect(find.textContaining('常用服务'), findsNothing);
    await tester.enterText(chatInput, '保留这条草稿');
    await pressChatButton(tester, '更多操作');
    await tapChatText(tester, '模型服务');
    await tester.tap(find.text('备用服务'));
    await tester.pump();
    service.selecting.complete();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('保留这条草稿'), findsOneWidget);
    expect(find.text('model-b'), findsNothing);
    expect(find.textContaining('备用服务'), findsNothing);
    expect(service.prompts, isEmpty);
    await pressChatButton(tester, '发送');
    expect(service.prompts, ['保留这条草稿']);
    expect(service.recipients, [secondaryProfile.id]);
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
        1,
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
}
