import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('登录页项目链接确实交给宿主打开且不触发登录', (tester) async {
    final information = _AppInformation();
    final backend = _CountingAdapter();
    await tester.pumpWidget(_host(information, backend: backend.adapter));
    await tester.pumpAndSettle();

    final link = find.text('开源项目: github.com/BUAASubnet/UBAA');
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(information.opened, <AppLink>[AppLink.project]);
    expect(backend.client.savedSession, isFalse);
    expect(find.byType(UbaaLoginView), findsOneWidget);
  });

  testWidgets('登录项目链接失败可复制并重试且保持输入', (tester) async {
    final information = _AppInformation()..failOpen = true;
    final backend = _CountingAdapter();
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(_host(information, backend: backend.adapter));
    await tester.pumpAndSettle();
    await _fillLogin(tester);
    final link = find.text('开源项目: github.com/BUAASubnet/UBAA');
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(find.text('链接未能打开'), findsOneWidget);
    expect(find.textContaining('合成系统错误'), findsNothing);
    await tester.tap(find.text('复制地址'));
    await tester.pumpAndSettle();
    expect(copied, AppLink.project.url);
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '学号'))
          .controller!
          .text,
      'fixture-student',
    );
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '密码'))
          .controller!
          .text,
      'fixture-password',
    );
    information.failOpen = false;
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(information.opened, <AppLink>[AppLink.project, AppLink.project]);
    expect(find.text('链接未能打开'), findsNothing);
    expect(backend.client.savedSession, isFalse);
    expect(find.byType(UbaaLoginView), findsOneWidget);
  });

  testWidgets('项目链接在途不重复打开且离开登录后迟到失败不显示旧对话框', (tester) async {
    final information = _AppInformation()..pending = Completer<bool>();
    final backend = _CountingAdapter();
    await tester.pumpWidget(_host(information, backend: backend.adapter));
    await tester.pumpAndSettle();
    await _fillLogin(tester);
    final link = find.text('开源项目: github.com/BUAASubnet/UBAA');
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pump();
    await tester.tap(link);
    await tester.pump();
    expect(information.opened, <AppLink>[AppLink.project]);
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    information.pending!.complete(false);
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(find.text('链接未能打开'), findsNothing);
    expect(backend.client.savedSession, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录忙碌时项目入口和选项文字都不可重复操作', (tester) async {
    final information = _AppInformation();
    final pause = AsyncPause();
    final backend = _CountingAdapter(loginPause: pause);
    await tester.pumpWidget(_host(information, backend: backend.adapter));
    await tester.pumpAndSettle();
    await _fillLogin(tester);
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await pause.reached;
    await tester.pump();
    await tester.tap(find.text('开源项目: github.com/BUAASubnet/UBAA'));
    await tester.pump();

    expect(information.opened, isEmpty);
    pause.release();
    await tester.pumpAndSettle();
    expect(backend.client.savedSession, isTrue);
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });
}

Widget _host(_AppInformation information, {FakeBridgeAdapter? backend}) =>
    buildTestHost(
      backend: backend ?? FakeBridgeAdapter(),
      localAccountStore: MemoryLocalAccountStore(),
      preferenceValues: acceptedPrivacyPreferences(),
      appInformation: information,
    );

class _AppInformation implements PlatformAppInformation {
  final opened = <AppLink>[];
  bool failOpen = false;
  Completer<bool>? pending;

  @override
  Future<bool> open(AppLink link) async {
    opened.add(link);
    if (failOpen) throw StateError('合成系统错误');
    return pending?.future ?? true;
  }

  @override
  Future<String?> version() async => '合成版本';
}

Future<void> _fillLogin(WidgetTester tester) async {
  await tester.enterText(
    find.widgetWithText(TextField, '学号'),
    'fixture-student',
  );
  await tester.enterText(
    find.widgetWithText(TextField, '密码'),
    'fixture-password',
  );
  await tester.pump();
}

final class _CountingAdapter {
  _CountingAdapter({AsyncPause? loginPause}) {
    client = FakeBridgeSessionClient()..loginPause = loginPause;
  }

  late final FakeBridgeSessionClient client;

  late final FakeBridgeAdapter adapter = FakeBridgeAdapter(
    openClientFactory: () => client,
    accountClientFactory: (_, _) => client,
  );
}
