import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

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

  testWidgets('已保存的手动登录恢复遮罩密码且点击登录前不认证', (tester) async {
    final backend = _CountingAdapter();
    await tester.pumpWidget(
      _host(
        _AppInformation(),
        backend: backend.adapter,
        vault: MemoryCredentialVault(initial: _savedCredential),
      ),
    );
    await tester.pumpAndSettle();

    final password = tester.widget<TextField>(
      find.widgetWithText(TextField, '密码'),
    );
    expect(password.obscureText, isTrue);
    expect(password.controller!.text, _savedCredential.password);
    expect(backend.client.savedSession, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(backend.client.savedSession, isTrue);
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });

  testWidgets('凭据保存失败在登录页提示且不重复登录', (tester) async {
    final backend = _CountingAdapter();
    final vault = _FailingVault()..failSave = true;
    await tester.pumpWidget(
      _host(_AppInformation(), backend: backend.adapter, vault: vault),
    );
    await tester.pumpAndSettle();
    await _fillLogin(tester);
    await tester.tap(find.widgetWithText(InkWell, '记住密码'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();

    expect(find.byType(UbaaMainShell), findsNothing);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(find.byType(FriendlyErrorCard), findsOneWidget);
    expect(backend.client.savedSession, isTrue);
    expect(backend.client.fetchedCoreSlots, isEmpty);
    expect(vault.saveAttempts, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('登录期间后台恢复不能吞掉已经确认登录的保存失败提示', (tester) async {
    final pause = AsyncPause();
    final backend = _CountingAdapter(loginPause: pause);
    final vault = _FailingVault()..failSave = true;
    var factoryCalls = 0;
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () {
          factoryCalls++;
          return backend.adapter;
        },
        localAccountStore: MemoryLocalAccountStore(),
        preferenceValues: acceptedPrivacyPreferences(),
        credentialVault: vault,
        reminderStore: MemoryYgdkReminderStore(),
        gradeScoreStore: MemoryGradeScoreStore(),
        appInformation: _AppInformation(),
      ),
    );
    await tester.pumpAndSettle();
    await _fillLogin(tester);
    await tester.tap(find.widgetWithText(InkWell, '记住密码'));
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await pause.reached;
    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(factoryCalls, 1);
    pause.release();
    await tester.pumpAndSettle();

    expect(factoryCalls, 1);
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(find.byType(FriendlyErrorCard), findsOneWidget);
    expect(backend.client.savedSession, isTrue);
    expect(backend.client.fetchedCoreSlots, isEmpty);
    expect(vault.saveAttempts, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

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
    await tester.tap(find.text('记住密码'));
    await tester.tap(find.text('自动登录'));
    await tester.tap(find.text('开源项目: github.com/BUAASubnet/UBAA'));
    await tester.pump();

    expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isFalse);
    expect(tester.widget<Checkbox>(find.byType(Checkbox).at(1)).value, isFalse);
    expect(information.opened, isEmpty);
    pause.release();
    await tester.pumpAndSettle();
    expect(backend.client.savedSession, isTrue);
    expect(find.byType(UbaaMainShell), findsOneWidget);
  });
}

Widget _host(
  _AppInformation information, {
  FakeBridgeAdapter? backend,
  CredentialVault? vault,
}) => buildTestHost(
  backend: backend ?? FakeBridgeAdapter(),
  localAccountStore: MemoryLocalAccountStore(),
  preferenceValues: acceptedPrivacyPreferences(),
  credentialVault: vault ?? MemoryCredentialVault(),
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

const _savedCredential = Credential(
  username: 'fixture-student',
  password: 'fixture-password',
);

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

class _FailingVault extends MemoryCredentialVault {
  bool failSave = false;
  int saveAttempts = 0;

  @override
  Future<void> save(Credential credential) async {
    saveAttempts++;
    if (failSave) {
      throw const CredentialVaultException(
        CredentialVaultErrorCode.storageFailure,
      );
    }
    await super.save(credential);
  }
}
