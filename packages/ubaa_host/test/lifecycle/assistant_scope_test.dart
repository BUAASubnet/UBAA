import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/phase_home.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('两帧间关闭再开启，旧助手页退出，首页和新入口可继续使用', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: await savedAccounts(),
        ),
      );
      final settings = find.byType(AssistantControls, skipOffstage: false);
      await pumpRecoveryUntil(tester, () => settings.evaluate().isNotEmpty);
      final shell = find.byType(UbaaMainShell, skipOffstage: false);
      final original = tester.state(shell);
      final controls = tester.widget<AssistantControls>(settings);
      final open = find.byTooltip('打开 UBAA 助手');
      expect(open, findsNothing);
      await controls.setEnabled(true);
      await pumpRecoveryUntil(tester, () => open.evaluate().isNotEmpty);
      await tester.tap(open);
      final intro = find.text('先添加一个模型服务');
      await pumpRecoveryUntil(tester, () => intro.evaluate().isNotEmpty);
      final route = ModalRoute.of(tester.element(intro))!;
      await controls.setEnabled(false);
      await controls.setEnabled(true);
      await tester.pumpAndSettle();
      expect(route.isActive, isFalse);
      expect(tester.state(shell), same(original));
      expect(find.byTooltip('目标跟进'), findsOneWidget);
      await tester.tap(open);
      await pumpRecoveryUntil(tester, () => intro.evaluate().isNotEmpty);
      expect(ModalRoute.of(tester.element(intro)), isNot(same(route)));
      await controls.setEnabled(false);
      await tester.pumpAndSettle();
      expect(open, findsNothing);
      expect(find.byTooltip('目标跟进'), findsNothing);
      expect(intro, findsNothing);
      expect(tester.state(shell), same(original));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('宿主同号重认证更新入口服务且保留入口，退出开始时便撤下入口', (tester) async {
    await tester.runAsync(() async {
      final accounts = await savedAccounts();
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: accounts,
        ),
      );
      final entry = find.byType(AssistantEntry, skipOffstage: false);
      await pumpRecoveryUntil(
        tester,
        () => find.byType(AssistantControls).evaluate().isNotEmpty,
      );
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      await session.setAssistantEnabled(true);
      await pumpRecoveryUntil(tester, () => entry.evaluate().isNotEmpty);
      final host = find.byType(AuthenticatedHost);
      final tree = tester.state(host);
      expect(tree.widget.key, ValueKey(session.current.sessionId));
      final original = tester.state(entry);
      final previous = session.assistant!;
      await tester.tap(find.byTooltip('打开 UBAA 助手'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('先添加一个模型服务').evaluate().isNotEmpty,
      );
      final route = ModalRoute.of(tester.element(find.text('先添加一个模型服务')));
      await previous.save(
        const AiModelProfile(
          id: '',
          name: '合成服务',
          baseUrl: 'https://example.invalid',
          model: 'fixture-model',
        ),
        'fixture-key',
      );
      await session.reauthenticateInPlace(
        const LoginInput(
          username: 'fixture-user',
          password: 'fixture-password',
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.text('有什么想问的？').evaluate().isNotEmpty,
      );
      expect(ModalRoute.of(tester.element(find.text('有什么想问的？'))), same(route));
      expect(session.assistant, isNot(same(previous)));
      expect(
        tester.widget<AssistantEntry>(entry).service,
        same(session.assistant),
      );
      expect(tester.state(entry), same(original));
      final cache = tester
          .widget<UbaaMainShell>(
            find.byType(UbaaMainShell, skipOffstage: false),
          )
          .cache;
      await cache.onClearBusinessCache!(cache.cacheAccountId!);
      await tester.pump();
      expect(tester.state(host), same(tree));
      expect(route!.isActive, isTrue);
      final logout = session.logout();
      await tester.pump();
      expect(entry, findsNothing);
      await logout;
      await tester.pumpAndSettle();
      expect(find.byType(UbaaLoginView), findsOneWidget);
      expect(route.isActive, isFalse);
      expect(host, findsNothing);
      expect(tree.mounted, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
