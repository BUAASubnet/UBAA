import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';
import 'package:ubaa_app/src/ui/theme.dart';

import 'harness.dart';

Future<ChatTestService> _openPhoneChat(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final service = ChatTestService();
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AssistantEntry(
        service: service,
        child: Scaffold(
          body: Column(
            children: [
              Builder(
                builder: (context) =>
                    AssistantEntry.headerButton(context) ??
                    const SizedBox.shrink(),
              ),
              TextButton(
                onPressed: () => fail('遮罩点击穿透到了首页'),
                child: const Text('下层操作'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await pressChatButton(tester, '打开 UBAA 助手');
  return service;
}

void main() {
  testWidgets('手机点击入口直接全屏进入，右上角菜单不含展开全屏与工具能力', (tester) async {
    await _openPhoneChat(tester);
    expect(tester.getTopLeft(find.byType(AppBar)).dy, lessThan(30));
    await pressChatButton(tester, '更多操作');
    expect(find.text('个人记忆'), findsOneWidget);
    expect(find.text('模型服务'), findsOneWidget);
    expect(find.text('展开全屏'), findsNothing);
    expect(find.text('切换半屏'), findsNothing);
    expect(find.text('工具能力'), findsNothing);
  });

  testWidgets('手机选择卡支持点选、自填发送、键盘提交和跳过', (tester) async {
    final service = await _openPhoneChat(tester);
    expect(find.byTooltip('新会话').hitTestable(), findsOneWidget);
    await askChat(tester, '安排复习');
    final answers = <String?>[];
    for (final action in ['今天', '发送自填答案', '回车', '跳过']) {
      service.lastTools!.onTask(
        AiTaskQuestion(
          question: '选择日期',
          options: const ['今天', '明天'],
          allowCustom: true,
          respond: answers.add,
        ),
      );
      await tester.pumpAndSettle();
      if (action == '今天' || action == '跳过') {
        await tapChatText(tester, action);
      } else {
        final field = find.widgetWithText(TextField, '其他（自定义输入）');
        await tester.enterText(field, '  周末  ');
        await tester.pump();
        if (action == '回车') {
          await tester.testTextInput.receiveAction(TextInputAction.send);
        } else {
          await pressChatButton(tester, action);
        }
      }
      await tester.pumpAndSettle();
      expect(find.text('选择日期'), findsNothing);
    }
    expect(answers, ['今天', '周末', '周末', null]);
    await service.output.close();
    await tester.pumpAndSettle();
  });

  testWidgets('手机助手弹键盘保留草稿且不遮挡输入框', (tester) async {
    final service = await _openPhoneChat(tester);
    final input = chatInput;
    await tester.enterText(input, '手机草稿');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(input).dy, lessThan(524));
    expect(tester.widget<TextField>(input).controller!.text, '手机草稿');
    expect(service.prompts, isEmpty);
  });

  testWidgets('手机助手发送后收起键盘，输入下一条时不被流式回答打断', (tester) async {
    final service = await _openPhoneChat(tester);
    await tester.enterText(chatInput, '查成绩');
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(service.prompts, ['查成绩']);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.enterText(chatInput, '下一条');
    await replyToChat(tester, service, '纯文本回复');
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text('下一条'), findsOneWidget);
  });

  testWidgets('提示框浮在顶部，不遮盖底部输入框和最新消息', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final service = await _openPhoneChat(tester);
    await askChat(tester, '查课表');
    await replyToChat(tester, service, '今天没课');

    await tester.tap(find.byTooltip('复制提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('已复制提问'), findsOneWidget);
    final toastRect = tester.getRect(
      find.byKey(const ValueKey('ubaa-top-feedback')),
    );
    final inputRect = tester.getRect(chatInput);
    expect(toastRect.bottom, lessThan(inputRect.top));
    // 清理定时器避免测试结束时残留 pending timer
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('待确认时系统返回不丢失当前步骤', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '创建待办');
    final answers = <bool>[];
    service.lastTools!.onTask(AiTaskApproval('创建待办', '期末复习', answers.add));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AiChatPage), findsOneWidget);
    expect(find.text('确认办理'), findsOneWidget);
    expect(answers, isEmpty);
    expect(service.output.hasListener, isTrue);
    await tapChatText(tester, '不办理');
    expect(answers, [false]);
    await service.output.close();
    await tester.pumpAndSettle();
  });

  testWidgets('普通生成期间左上角返回按钮始终可见，返回首页后继续在后台生成，再次进入可续接完整回复', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '查课表');
    service.output.add('前半段');
    await tester.pump();
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text('model-a'), findsNothing);
    expect(find.textContaining('常用服务'), findsNothing);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.byType(AiChatPage), findsNothing);
    expect(service.output.hasListener, isTrue);
    expect(find.text('回复中'), findsOneWidget);

    service.output.add('后半段');
    await service.output.close();
    await tester.pumpAndSettle();
    expect(find.text('AI 助手'), findsOneWidget);

    await pressChatButton(tester, '打开 UBAA 助手');
    expect(find.text('查课表'), findsWidgets);
    expect(find.textContaining('前半段后半段', findRichText: true), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '打开 UBAA 助手');
    expect(find.text('查课表'), findsNothing);
    expect(find.textContaining('前半段后半段', findRichText: true), findsNothing);
  });

  testWidgets('已读完的空闲会话退回首页后再次点击入口默认开启新会话；保留未发草稿时则继续原会话', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '查今日课表');
    await replyToChat(tester, service, '今天有两节课');
    expect(find.text('查今日课表'), findsWidgets);

    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '打开 UBAA 助手');
    expect(find.text('查今日课表'), findsNothing);
    expect(find.textContaining('今天有两节课', findRichText: true), findsNothing);

    await askChat(tester, '查成绩');
    await replyToChat(tester, service, '均分 90');
    await tester.enterText(chatInput, '顺便看看排名');
    await tester.pump();
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    await pressChatButton(tester, '打开 UBAA 助手');
    expect(find.text('查成绩'), findsWidgets);
    expect(tester.widget<TextField>(chatInput).controller!.text, '顺便看看排名');
  });

  testWidgets('后台运行时收到确认步骤会挂起等待，首页提示并在返回对话后继续完成', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '创建待办');
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.byType(AiChatPage), findsNothing);

    final answers = <bool>[];
    service.lastTools!.onTask(AiTaskApproval('创建待办', '期末复习', answers.add));
    await tester.pumpAndSettle();
    expect(find.text('待确认'), findsOneWidget);

    await pressChatButton(tester, 'UBAA 助手等待确认');
    expect(find.text('确认办理'), findsOneWidget);
    await tester.tap(find.text('确认办理'));
    await tester.pump();
    expect(answers, [true]);
    service.lastTools!.onTask(
      AiLedgerReceipt(
        1,
        'agenda_manage',
        '期末复习',
        AiLedgerState.succeeded,
        null,
      ),
    );
    service.lastTools!.onTask(
      const AiTaskFinished(stop: AiTaskStop.finished, historySaved: true),
    );
    await replyToChat(tester, service, '已创建待办');
    expect(find.textContaining('已创建待办', findRichText: true), findsOneWidget);
  });
}
