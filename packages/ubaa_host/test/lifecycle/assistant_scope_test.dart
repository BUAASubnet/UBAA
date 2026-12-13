import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/phase_home.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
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
      await pumpRecoveryUntil(tester, () => entry.evaluate().isNotEmpty);
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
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
      final logout = session.logout();
      await tester.pump();
      expect(entry, findsNothing);
      await logout;
      await tester.pumpAndSettle();
      expect(find.byType(UbaaLoginView), findsOneWidget);
      expect(route!.isActive, isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
