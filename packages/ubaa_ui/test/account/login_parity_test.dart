import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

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

  for (final loading in <bool>[false, true]) {
    testWidgets('忙碌或安全保险箱不可用时整组选项禁用：忙碌=$loading', (tester) async {
      var changes = 0;
      await tester.pumpWidget(
        _login(
          loading: loading,
          persistenceAvailable: loading,
          rememberChanged: (_) => changes++,
          autoChanged: (_) => changes++,
        ),
      );

      for (final label in <String>['记住密码', '自动登录']) {
        await tester.ensureVisible(find.text(label));
        await tester.tap(find.text(label));
      }
      for (final checkbox in find.byType(Checkbox).evaluate()) {
        await tester.tapAt(tester.getCenter(find.byWidget(checkbox.widget)));
      }
      await tester.pump();

      expect(changes, 0);
      expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            // 只检查“记住密码”“自动登录”两项；隐私政策勾选行单独覆盖。
            .take(2)
            .every((checkbox) => checkbox.onChanged == null),
        isTrue,
      );
    });
  }
}

Widget _login({
  bool loading = false,
  bool accepted = true,
  Future<void> Function()? accept,
  bool persistenceAvailable = true,
  VoidCallback? submit,
  ValueChanged<bool>? rememberChanged,
  ValueChanged<bool>? autoChanged,
}) => MaterialApp(
  theme: UbaaTheme.light(),
  home: UbaaLoginView(
    username: 'account-fixture',
    password: 'synthetic-password',
    captcha: '',
    rememberPassword: false,
    autoLogin: false,
    error: null,
    isLoading: loading,
    credentialPersistenceAvailable: persistenceAvailable,
    onUsernameChanged: (_) {},
    onPasswordChanged: (_) {},
    onCaptchaChanged: (_) {},
    onRememberPasswordChanged: rememberChanged ?? (_) {},
    onAutoLoginChanged: autoChanged ?? (_) {},
    onSubmit: submit ?? () {},
    privacyAccepted: accepted,
    onAcceptPrivacy: accept ?? () async {},
  ),
);
