import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/grades/watch/backend.dart';

void main() {
  testWidgets('清除账号时账号目录删除失败也能退出，并明确提示本机未完全清除', (tester) async {
    await tester.runAsync(() async {
      final accounts = MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'grade-watch-fixture',
          username: 'grade-watch-fixture',
        ),
      );
      await tester.pumpWidget(
        UbaaFlutterApp(
          preferenceValues: acceptedPrivacyPreferences(),
          backend: createGradeWatchAdapter()
            ..onClearAccount = (_) => throw StateError("合成清理失败"),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byIcon(Icons.settings_outlined).evaluate().isNotEmpty,
      );
      await tester.tap(find.byIcon(Icons.settings_outlined));
      await tester.pumpAndSettle();
      final button = find.text('退出并清除本机数据');
      await tester.scrollUntilVisible(
        button,
        300,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey<String>('feature-pages')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '退出并清除'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.byType(UbaaLoginView), findsOneWidget);
      expect(find.text('部分本机数据未清除，请重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}
