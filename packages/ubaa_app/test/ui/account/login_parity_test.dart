import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ui.dart';

void main() {
  for (final agree in [false, true]) {
    testWidgets('未勾选时等待明确选择，选择同意=$agree', (tester) async {
      var submits = 0;
      await tester.pumpWidget(_login(accepted: false, submit: () => submits++));
      final login = find.widgetWithText(FilledButton, '登录');
      await tester.ensureVisible(login);
      await tester.tap(login);
      await tester.pumpAndSettle();
      expect(submits, 0);
      await tester.binding.handlePopRoute();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.text(agree ? '同意' : '不同意'));
      await tester.pumpAndSettle();
      expect(submits, agree ? 1 : 0);
      expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, agree);
    });
  }

  testWidgets('只勾选不记录，提交时先保存同意再调用登录', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _login(
        accepted: false,
        accept: () async => calls.add('接受'),
        submit: () => calls.add('登录'),
      ),
    );
    final checkbox = find.byType(Checkbox).last;
    await tester.ensureVisible(checkbox);
    expect(tester.widget<Checkbox>(checkbox).value, isFalse);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    final login = find.widgetWithText(FilledButton, '登录');
    await tester.ensureVisible(login);
    await tester.tap(login);
    await tester.pumpAndSettle();
    expect(calls, ['接受', '登录']);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('旧登录忙碌时按钮及键盘完成均不再次提交', (tester) async {
    var submits = 0;
    await tester.pumpWidget(_login(loading: true, submit: () => submits++));
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton).first).onPressed,
      isNull,
    );
    final field = tester.widget<TextField>(
      find.widgetWithText(TextField, '密码'),
    );
    field.onSubmitted?.call('synthetic-password');
    expect(submits, 0);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '显示密码',
            ),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('安全存储不可用时说明临时登录范围且允许手动提交', (tester) async {
    var submitted = false;
    await tester.pumpWidget(
      _login(persistenceAvailable: false, submit: () => submitted = true),
    );
    expect(find.textContaining('仅在内存中保留'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    expect(submitted, isTrue);
  });
}

Widget _login({
  bool loading = false,
  bool accepted = true,
  Future<void> Function()? accept,
  bool persistenceAvailable = true,
  VoidCallback? submit,
}) => MaterialApp(
  theme: UbaaTheme.light(),
  home: UbaaLoginView(
    username: 'account-fixture',
    password: 'synthetic-password',
    error: null,
    isLoading: loading,
    credentialPersistenceAvailable: persistenceAvailable,
    onUsernameChanged: (_) {},
    onPasswordChanged: (_) {},
    onSubmit: submit ?? () {},
    privacyAccepted: accepted,
    onAcceptPrivacy: accept ?? () async {},
  ),
);
