import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_host/src/phase_home.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('普通设置独立提供助手开关和清理，首次启用需确认，启停保留原外壳', (tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          localAccountStore: await savedAccounts(),
          initialDestination: UiDestination.settings,
        ),
      );
      final shell = find.byType(UbaaMainShell);
      await pumpRecoveryUntil(tester, () => shell.evaluate().isNotEmpty);
      final initial = tester.state(shell);
      final session = tester
          .widget<HostPhaseHome>(find.byType(HostPhaseHome))
          .session;
      final client = session.activeClient;
      final toggle = find.byKey(const ValueKey('assistant-switch'));
      expect(find.text('校园助手'), findsOneWidget);
      expect(find.byType(AssistantEntry), findsNothing);
      expect(find.text('模型服务'), findsNothing);
      await tester.tap(find.text('清除本机 AI 数据'));
      await tester.pumpAndSettle();
      expect(find.text('确认清除'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(session.assistant, isNull);
      await tester.tap(toggle);
      await pumpRecoveryUntil(
        tester,
        () => find.text('开启助手').evaluate().isNotEmpty,
      );
      expect(find.textContaining('接收方：尚未配置'), findsOneWidget);
      expect(session.assistant, isNull);
      await tester.tap(find.text('开启助手'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('模型服务').evaluate().isNotEmpty,
      );
      expect(find.byType(AssistantEntry), findsOneWidget);
      expect(tester.state(shell), same(initial));
      await tester.tap(toggle);
      await pumpRecoveryUntil(
        tester,
        () => find.byType(AssistantEntry).evaluate().isEmpty,
      );
      expect(session.assistant, isNull);
      expect(session.activeClient, same(client));
      expect(tester.state(shell), same(initial));
      expect(find.text('模型服务'), findsNothing);
      expect(find.text('清除本机 AI 数据'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
