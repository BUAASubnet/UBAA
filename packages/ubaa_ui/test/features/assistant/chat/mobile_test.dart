import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/theme.dart';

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
              Builder(builder: AssistantEntry.home),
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
  testWidgets('手机选择卡支持点选、自填发送、键盘提交和跳过', (tester) async {
    final service = await _openPhoneChat(tester);
    expect(find.byTooltip('新会话').hitTestable(), findsOneWidget);
    await pressChatButton(tester, '展开全屏');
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
  testWidgets('手机助手半屏和全屏共用同一草稿和对话，弹键盘不遮输入框', (tester) async {
    final service = await _openPhoneChat(tester);
    final input = chatInput;
    expect(tester.getTopLeft(find.byType(AppBar)).dy, greaterThan(280));
    await tester.enterText(input, '手机草稿');
    await pressChatButton(tester, '展开全屏');
    expect(tester.getTopLeft(find.byType(AppBar)).dy, lessThan(30));
    await pressChatButton(tester, '切换半屏');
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
    await replyToChat(tester, service, '本机卡片已显示');
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.text('下一条'), findsOneWidget);
  });

  testWidgets('手机助手点击空白收起键盘，保留草稿', (tester) async {
    final service = await _openPhoneChat(tester);
    await tester.enterText(chatInput, '原问题');
    await tester.pump();
    await tester.tap(find.text('有什么想问的？'));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(chatInput).controller!.text, '原问题');
    expect(service.prompts, isEmpty);
  });

  testWidgets('手机助手滚动消息收起键盘，保留草稿', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '原问题');
    await replyToChat(tester, service, '长回答\n\n' * 20);
    await tester.enterText(chatInput, '保留草稿');
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.drag(find.byType(ListView), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.text('保留草稿'), findsOneWidget);
    expect(service.prompts, ['原问题']);
  });

  testWidgets('半屏进行中点击遮罩保留任务，停止后允许关闭并清理临时会话', (tester) async {
    final service = await _openPhoneChat(tester);
    await pressChatButton(tester, '临时对话');
    expect(find.text('临时对话 · 不保存历史'), findsOneWidget);
    final resets = service.resets;
    await askChat(tester, '临时问题');
    expect(service.output.hasListener, isTrue);
    await tester.tapAt(tester.getCenter(find.text('下层操作')));
    await tester.pumpAndSettle();
    expect(service.output.hasListener, isTrue);
    expect(service.resets, resets);
    await pressChatButton(tester, '停止生成');
    await tester.tapAt(tester.getCenter(find.text('下层操作')));
    await tester.pumpAndSettle();
    expect(find.byType(AiChatPage), findsNothing);
    expect(service.output.hasListener, isFalse);
    expect(service.resets, resets + 1);
    expect(service.created, isEmpty);
    expect(service.prompts, ['临时问题']);
  });

  testWidgets('半屏下拉不打断任务，点击遮罩不提交待办', (tester) async {
    final service = await _openPhoneChat(tester);
    final title = find.text('UBAA 助手');
    await pressChatButton(tester, '展开全屏');
    await tester.drag(title, const Offset(0, 160));
    await tester.pumpAndSettle();
    await pressChatButton(tester, '切换半屏');
    await askChat(tester, '完成复习');
    bool? review;
    service.lastTools!.onTask(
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
    await tester.tapAt(tester.getCenter(find.text('下层操作')));
    await tester.pumpAndSettle();
    expect(review, isNull);
    await tester.tap(find.text('拒绝'));
    await tester.pump();
    expect(review, isFalse);
    expect(service.output.hasListener, isTrue);
    await tester.drag(title, const Offset(0, -100));
    await tester.pump();
    expect(find.byType(AiChatPage), findsOneWidget);
    await tester.drag(title, const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(service.output.hasListener, isTrue);
    await pressChatButton(tester, '停止生成');
    await tester.drag(title, const Offset(0, 160));
    await tester.pumpAndSettle();
    expect(find.byType(AiChatPage), findsNothing);
    expect(service.output.hasListener, isFalse);
    expect(service.prompts, ['完成复习']);
  });

  testWidgets('半屏待确认时遮罩、标题下拉和系统返回均不丢失当前步骤', (tester) async {
    final service = await _openPhoneChat(tester);
    await askChat(tester, '创建待办');
    final answers = <bool>[];
    service.lastTools!.onTask(AiTaskApproval('创建待办', '期末复习', answers.add));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('下层操作')));
    await tester.drag(find.text('UBAA 助手'), const Offset(0, 160));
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
}
