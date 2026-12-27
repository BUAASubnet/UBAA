import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/host/phase_home.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('手机端在首页/学习/校园右上角展示主色胶囊入口，取消负一屏，且区分未配置新用户与主动关闭', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final accounts = await savedAccounts();
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: accounts,
        ),
      );
      final homeEntry = find.byKey(const ValueKey('assistant-entry-home'));
      await pumpRecoveryUntil(tester, () => homeEntry.evaluate().isNotEmpty);

      // 不再使用负一屏 PageView 或旧 SearchBar
      expect(find.byType(PageView), findsNothing);
      expect(find.byType(SearchBar), findsNothing);
      expect(find.text('AI 助手'), findsOneWidget);
      expect(find.byTooltip('开启 UBAA 助手'), findsOneWidget);

      // 未配置新用户点击胶囊弹出开启确认框，取消后仍保持可见
      await tester.tap(homeEntry);
      await pumpRecoveryUntil(
        tester,
        () => find.text('开启校园助手？').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(homeEntry, findsOneWidget);

      // 切到「学习」「校园」均展示顶栏胶囊；「日程」「我的」不展示
      await tester.tap(find.byKey(const ValueKey('tab-学习')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('assistant-entry-study')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('tab-校园')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('assistant-entry-campus')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('tab-日程')));
      await tester.pumpAndSettle();
      expect(find.text('AI 助手'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('tab-我的')));
      await tester.pumpAndSettle();
      expect(find.text('AI 助手'), findsNothing);

      // 开启助手后，从「学习」页右上角直接打开对话页，返回仍回到「学习」页
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      await session.setAssistantEnabled(true);
      await tester.tap(find.byKey(const ValueKey('tab-学习')));
      await tester.pumpAndSettle();
      await pumpRecoveryUntil(
        tester,
        () => find.byTooltip('打开 UBAA 助手').evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('assistant-entry-study')));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(AiChatPage).evaluate().isNotEmpty,
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(AiChatPage), findsNothing);
      expect(find.widgetWithText(AppBar, '学习'), findsOneWidget);

      // 在设置里主动关闭后，顶栏入口自动隐藏
      await session.setAssistantEnabled(false);
      await pumpRecoveryUntil(
        tester,
        () => find
            .byKey(const ValueKey('assistant-entry-study'))
            .evaluate()
            .isEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('tab-首页')));
      await tester.pumpAndSettle();
      expect(homeEntry, findsNothing);

      // 重启重新挂载同一账号，依然保持隐藏（尊重用户主动关闭）
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.widgetWithText(AppBar, '首页').evaluate().isNotEmpty,
      );
      await pumpRecoveryUntil(
        tester,
        () => tester
            .widget<HostPhaseHome>(find.byType(HostPhaseHome))
            .session
            .assistantExplicitlyDisabled,
      );
      await tester.pumpAndSettle();
      expect(homeEntry, findsNothing);

      // 重新开启后入口恢复
      final restartedSession = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      await restartedSession.setAssistantEnabled(true);
      await pumpRecoveryUntil(tester, () => homeEntry.evaluate().isNotEmpty);

      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets(
    '宽屏与桌面侧边栏常驻 AI 助手入口，顶栏不重复，主动关闭后隐藏',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        await tester.pumpWidget(
          buildTestHost(
            backend: FakeBridgeAdapter(),
            localAccountStore: await savedAccounts(),
          ),
        );
        final railEntry = find.byKey(const ValueKey('assistant-entry-rail'));
        await pumpRecoveryUntil(tester, () => railEntry.evaluate().isNotEmpty);

        // 仅出现在侧栏，不重复出现在首页顶栏
        expect(
          find.byKey(const ValueKey('assistant-entry-home')),
          findsNothing,
        );
        expect(find.text('AI 助手'), findsOneWidget);
        expect(find.byTooltip('开启 UBAA 助手'), findsOneWidget);
        expect(find.text('⌘K'), findsNothing);

        // 开启后在桌面端展示快捷键提示，点击直接打开对话页
        final session = tester
            .widget<HostPhaseHome>(find.byType(HostPhaseHome))
            .session;
        await session.setAssistantEnabled(true);
        await pumpRecoveryUntil(
          tester,
          () => find.byTooltip('打开 UBAA 助手').evaluate().isNotEmpty,
        );
        expect(find.text('⌘K'), findsOneWidget);

        await tester.tap(railEntry);
        await pumpRecoveryUntil(
          tester,
          () => find.byType(AiChatPage).evaluate().isNotEmpty,
        );
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();

        // 收窄至图标栏宽度（600..999px）仍保留侧栏入口且无溢出
        tester.view.physicalSize = const Size(760, 800);
        await tester.pumpAndSettle();
        expect(railEntry, findsOneWidget);
        expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 主动关闭后侧栏入口隐藏
        await session.setAssistantEnabled(false);
        await pumpRecoveryUntil(tester, () => railEntry.evaluate().isEmpty);

        await tester.pumpWidget(const SizedBox());
      });
    },
  );
}
