import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' show pumpRecoveryUntil;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/grades/watch/backend.dart';

void main() {
  testWidgets('清除账号时成绩文件损坏也能退出，并明确提示本机未完全清除', (tester) async {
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
          backend: GradeWatchBackend(),
          localAccountStore: accounts,
          credentialVault: MemoryCredentialVault(),
          gradeScoreStore: _FailingClearStore(),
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

class _FailingClearStore implements GradeScoreStore {
  final delegate = MemoryGradeScoreStore();
  @override
  Future<GradeScoreBaseline?> update(
    String account,
    ConnectionMode route,
    GradeScoreBaseline value,
  ) => delegate.update(account, route, value);
  @override
  Future<void> clearAccount(String account) async {
    throw const FormatException('合成基线损坏');
  }
}
