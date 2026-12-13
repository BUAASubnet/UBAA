import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/home_shell_harness.dart';
import '../../support/home_todos.dart';
import 'package:ubaa_ui/src/app/shell.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/theme.dart';

class _Service implements AiService {
  @override
  bool sensitiveInput(String text) => false;

  @override
  Future<List<AiModelProfile>> profiles() async => const [
    AiModelProfile(
      id: 'one',
      name: '本机合成',
      baseUrl: 'https://example.invalid',
      model: 'demo',
      fullAccess: true,
    ),
  ];
  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async => '合成';
  AiGuideCommand command = AiGuideCommand.bellTimes;
  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) async* {
    final card = await tools!.guide!(
      AiGuidePlan(
        command: command,
        confirm: (impact) {
          final decision = Completer<bool>();
          tools.onTask(
            AiTaskApproval(
              command.label,
              impact,
              decision.complete,
              accept: '确认执行',
            ),
          );
          return decision.future;
        },
        section: command == AiGuideCommand.bellTimes ? 3 : null,
      ),
      () async => true,
    );
    if (card != null) tools.onCard(card);
    yield '详见本机卡片';
  }

  @override
  void resetTemporary() {}
  @override
  dynamic noSuchMethod(Invocation call) => fail('未请求其他业务');
}

void main() {
  testWidgets('普通消息能查作息、切换设备外观并实际导航到设置，无需先点办理', (tester) async {
    final service = _Service();
    final changes = <ThemeMode>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AssistantEntry(
          service: service,
          device: () => tester
              .state<WidgetNavigationState>(
                find.byType(UbaaMainShell, skipOffstage: false),
              )
              .assistantDevice(),
          child: HomeShellHarness(
            project: homeTodoFixture,
            fixture: ShellFixture(
              snapshots: resolvedHomeSnapshots(),
              onLogout: () async => fail('不可退出'),
              onLogoutAndClearAccount: () async => fail('不可删账号'),
              appearance: UiAppearanceSettings(onThemeModeChanged: changes.add),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打开 UBAA 助手').first);
    await tester.pumpAndSettle();
    Future<void> ask(String prompt, AiGuideCommand command) async {
      service.command = command;
      await tester.enterText(find.byType(TextField).last, prompt);
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      if (command.kind != AiGuideKind.query &&
          command.kind != AiGuideKind.inspect) {
        if (command == AiGuideCommand.dark) expect(changes, isEmpty);
        final confirm = find.text('确认执行');
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
      }
    }

    await ask('第三节下课几点？', AiGuideCommand.bellTimes);
    expect(find.textContaining('09:50–10:35'), findsOneWidget);
    await ask('沙河图书馆哪里能充电？本科生学业审核看什么？', AiGuideCommand.publicCampus);
    expect(find.textContaining('USB'), findsWidgets);
    expect(find.textContaining('有效学分'), findsWidgets);
    expect(
      find.textContaining('news.buaa.edu.cn/info/1004/70089.htm'),
      findsOneWidget,
    );
    expect(
      find.textContaining('news.buaa.edu.cn/info/1002/68448.htm'),
      findsOneWidget,
    );
    expect(changes, isEmpty);
    await ask('帮我调成深色', AiGuideCommand.dark);
    expect(changes, [ThemeMode.dark]);
    await ask('请打开隐私政策全文', AiGuideCommand.policy);
    expect(find.textContaining('隐私政策'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await ask('带我到偏好设置', AiGuideCommand.settings);
    expect(find.text('外观主题'), findsOneWidget);
  });
}
