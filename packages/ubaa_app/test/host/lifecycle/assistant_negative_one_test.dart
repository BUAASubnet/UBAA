import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/host/phase_home.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('手机首页不再显示顶部搜索栏，未开启时点左上角弹出开启提示，开启后可右滑进入负一屏 AI 助手并返回', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: await savedAccounts(),
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find
            .byKey(const ValueKey('home-assistant-entry'))
            .evaluate()
            .isNotEmpty,
      );

      // 首页顶部不再展示 SearchBar
      expect(find.byType(SearchBar), findsNothing);
      expect(find.text('问问 UBAA 助手'), findsNothing);

      // 未开启时左上角提示「开启 UBAA 助手」，点击弹出开启确认框
      expect(find.byTooltip('开启 UBAA 助手'), findsOneWidget);
      await tester.tap(find.byTooltip('开启 UBAA 助手'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('开启校园助手？').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      // 未开启时从首页右滑可滑入负一屏未开启引导页
      await tester.fling(
        find.byKey(const ValueKey('home-negative-one-pager')),
        const Offset(300, 0),
        900,
      );
      await tester.pumpAndSettle();
      expect(find.text('尚未开启 UBAA 助手'), findsOneWidget);
      expect(find.text('开启 AI 助手'), findsOneWidget);

      // 点返回回到首页
      await tester.tap(find.byTooltip('返回首页'));
      await tester.pumpAndSettle();
      expect(find.text('尚未开启 UBAA 助手'), findsNothing);

      // 开启助手后，左上角变为「打开 UBAA 助手」
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      await session.setAssistantEnabled(true);
      await pumpRecoveryUntil(
        tester,
        () => find.byTooltip('打开 UBAA 助手').evaluate().isNotEmpty,
      );

      // 方式一：点击首页左上角平滑进入负一屏 AI 助手
      await tester.tap(find.byTooltip('打开 UBAA 助手'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('先添加一个模型服务').evaluate().isNotEmpty,
      );
      expect(find.byTooltip('返回首页'), findsOneWidget);

      // 方式二：系统返回键从负一屏回到首页
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);

      // 方式三：首页右滑进入负一屏 AI 助手，左滑返回首页
      await tester.fling(
        find.byKey(const ValueKey('home-negative-one-pager')),
        const Offset(300, 0),
        900,
      );
      await tester.pumpAndSettle();
      expect(find.text('先添加一个模型服务'), findsOneWidget);

      await tester.fling(
        find.byKey(const ValueKey('home-negative-one-pager')),
        const Offset(-300, 0),
        900,
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('打开 UBAA 助手'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
