import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/controls.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/features/assistant/suggestions.dart';
import 'package:ubaa_ui/src/features/assistant/settings.dart';
import 'package:ubaa_ui/src/theme.dart';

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
                    Builder(builder: AssistantEntry.home),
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
    testWidgets('普通设置在助手${enabled ? '开启' : '关闭'}时独立清理，清除后不再提供旧模型建议', (
      tester,
    ) async {
      final service = ChatTestService();
      final content = Scaffold(
        body: Column(
          children: [
            const AssistantSettingsCard(),
            Builder(
              builder: (context) =>
                  assistantSuggestion(context, '检查作业', '草稿') ??
                  const SizedBox.shrink(),
            ),
          ],
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AssistantControls(
            enabled: enabled,
            setEnabled: (_) async => fail('清理不应切换助手'),
            recipient: () async => fail('不应加载接收方'),
            clearLocalData: service.clearLocalData,
            child: enabled
                ? AssistantEntry(service: service, child: content)
                : content,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('检查作业'), enabled ? findsOneWidget : findsNothing);
      await tester.tap(find.text('清除本机 AI 数据'));
      await tester.pumpAndSettle();
      expect(service.clears, 0);
      await tester.tap(find.text('确认清除'));
      await tester.pumpAndSettle();
      expect(service.clears, 1);
      expect(find.text('本机 AI 数据已清除'), findsOneWidget);
      expect(find.text('检查作业'), findsNothing);
      if (!enabled) expect(service.reads, 0);
    });
  }

  for (final phone in [true, false]) {
    testWidgets('${phone ? '半屏' : '全屏'}重认证保留聊天页和草稿，新提问只用新服务', (tester) async {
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
      AiTaskAgendaReview(
        AgendaContent(kind: AgendaKind.task, title: '复习', allDay: false),
        null,
        (value) => review = value,
        mark: (completed: true, school: false),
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

  testWidgets('重命名历史时终止作用域，编辑弹窗不能留在首页', (tester) async {
    final old = ChatTestService()..history.add(chatItem('id', '原会话'));
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '历史对话');
    await pressChatButton(tester, '会话操作');
    await tapChatText(tester, '重命名');
    expect(find.text('重命名对话'), findsOneWidget);
    await _mount(tester, null);
    expect(find.text('重命名对话'), findsNothing);
    expect(find.text('普通首页'), findsOneWidget);
    expect(old.history.single.title, '原会话');
  });

  testWidgets('重认证作废旧的清除确认，模型设置原页换用新服务', (tester) async {
    final old = ChatTestService();
    final next = ChatTestService()..items = [secondaryProfile];
    await _mount(tester, old);
    await tapChatText(tester, '模型服务');
    final page = find.byType(AiSettingsPage);
    final state = tester.state(page);
    await tester.ensureVisible(find.text('清除本机 AI 数据'));
    await tapChatText(tester, '清除本机 AI 数据');
    expect(find.text('确认清除'), findsOneWidget);
    await _mount(tester, next);
    expect(find.text('确认清除'), findsNothing);
    expect(tester.state(page), same(state));
    expect(tester.widget<AiSettingsPage>(page).service, same(next));
    expect(old.clears, 0);
    expect(next.clears, 0);
  });

  testWidgets('作用域终止同时移除聊天、下级设置和确认框，保留无关路由', (tester) async {
    final old = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '模型服务');
    await tester.ensureVisible(find.text('清除本机 AI 数据'));
    await tapChatText(tester, '清除本机 AI 数据');
    expect(find.text('确认清除'), findsOneWidget);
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
    expect(old.clears, 0);
  });

  testWidgets('换号或同名重登移除旧输入弹窗和聊天页，不向新账号交付草稿', (tester) async {
    final old = ChatTestService();
    await _mount(tester, old);
    await pressChatButton(tester, '打开 UBAA 助手');
    await pressChatButton(tester, '从通知导入');
    expect(find.text('提取并核对'), findsOneWidget);
    await _mount(tester, ChatTestService(), generation: 2);
    expect(find.text('提取并核对'), findsNothing);
    expect(find.byType(AiChatPage, skipOffstage: false), findsNothing);
    expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);
  });
}
