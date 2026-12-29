import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_flutter/command_auth.dart';

Map<String, dynamic> _login({bool saved = false, bool reauth = false}) => {
  'kind': 'login',
  'owner': saved ? 'test-owner' : null,
  'reauth': reauth,
  'consent': {'remember': saved, 'auto_login': false, 'captcha_in_chat': false},
};

Map<String, dynamic> _captcha() => {
  'kind': 'captcha',
  'route': 'webvpn',
  'width': 2,
  'height': 1,
  'rgba': base64Encode(Uint8List(8)),
};

void main() {
  testWidgets('初次命令登录需主动选择授权，取消记住同时取消自动登录', (tester) async {
    final replies = <Map<String, Object>>[];
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(_login(), replies.add),
    );
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
    List<bool?> options() => tester
        .widgetList<Checkbox>(find.byType(Checkbox))
        .map((box) => box.value)
        .toList();
    expect(options(), [false, false, false]);
    await tester.tap(find.text('自动登录'));
    await tester.pump();
    expect(options(), [true, true, false]);
    await tester.tap(find.text('记住密码'));
    await tester.pump();
    expect(options(), [false, false, false]);
    await tester.tap(find.text('在 MCP 对话中显示验证码'));
    await tester.enterText(fields.first, ' test-owner ');
    await tester.enterText(fields.last, 'synthetic-input');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pump();
    expect(replies.single, {
      'action': 'login',
      'username': 'test-owner',
      'password': 'synthetic-input',
      'consent': {
        'remember': false,
        'auto_login': false,
        'captcha_in_chat': true,
      },
    });
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
  });

  testWidgets('同一窗口用回车完成登录和 WebVPN 补验，验证码回复不携带凭据', (tester) async {
    final replies = <Map<String, Object>>[];
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(_login(), replies.add),
    );
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.first, 'test-owner');
    await tester.enterText(fields.last, 'synthetic-input');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(replies.single['action'], 'login');

    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(_captcha(), replies.add),
    );
    await tester.pumpAndSettle();
    expect(fields, findsOneWidget);
    expect(tester.widget<TextField>(fields).controller!.text, isEmpty);
    await tester.enterText(fields, ' next ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(replies.skip(1), [
      {'action': 'answer', 'answer': 'next'},
    ]);
  });

  testWidgets('仅记住密码仍等待本机确认，补验锁定账号且不显示授权选项', (tester) async {
    final replies = <Map<String, Object>>[];
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(
        _login(saved: true, reauth: true),
        replies.add,
      ),
    );
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(tester.widget<TextField>(fields.first).readOnly, isTrue);
    expect(tester.widget<TextField>(fields.last).controller!.text, isEmpty);
    expect(find.byType(Checkbox), findsNothing);
    expect(replies, isEmpty);
    await tester.tap(find.text('使用已保存的密码继续'));
    expect(replies.single['password'], isEmpty);
    expect(replies.single['username'], 'test-owner');
  });

  testWidgets('WebVPN 复用验证码组件，刷新后丢弃原图和答案，只提交一次', (tester) async {
    final replies = <Map<String, Object>>[];
    final first = CommandAuthWindow.fromMessage(_captcha(), replies.add);
    await tester.pumpWidget(first);
    await tester.pumpAndSettle();
    expect(find.text('WebVPN 登录验证'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'old');
    await tester.tap(find.byKey(const ValueKey('captcha-image-webVpn')));
    await tester.pump();
    expect(replies.single, {'action': 'refresh'});
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(_captcha(), replies.add),
    );
    await tester.pumpAndSettle();
    expect(first.verification!.frame!.isReleased, isTrue);
    expect(find.text('old'), findsNothing);
    await tester.enterText(find.byType(TextField), ' code ');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('captcha-submit')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(replies, [
      {'action': 'refresh'},
      {'action': 'answer', 'answer': 'code'},
    ]);
  });

  testWidgets('未通过验证时只提示使用新图片，不显示上次输入', (tester) async {
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage({..._captcha(), 'rejected': true}, (_) {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('验证未通过，请输入新图片中的验证码。'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  testWidgets('取消不附带已输入的内容', (tester) async {
    final replies = <Map<String, Object>>[];
    await tester.pumpWidget(
      CommandAuthWindow.fromMessage(_login(), replies.add),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'synthetic-input');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(replies.single, {'action': 'cancel'});
    expect(find.byType(UbaaCommandLogin), findsOneWidget);
  });

  test('拒绝越界的像素帧和未约定路线', () {
    for (final bad in [
      {..._captcha(), 'width': 1025},
      {..._captcha(), 'height': 2},
      {..._captcha(), 'route': 'other'},
    ]) {
      expect(
        () => CommandAuthWindow.fromMessage(bad, (_) {}),
        throwsFormatException,
      );
    }
  });
}
