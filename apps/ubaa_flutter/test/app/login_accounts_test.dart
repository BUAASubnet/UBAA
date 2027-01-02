import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../store/support/render.dart';

void main() {
  final output = Platform.environment['UBAA_VISUAL_DUMP_DIR'];
  const screen = ValueKey('login');
  Future<void> mount(
    WidgetTester tester,
    LocalAccountStore accounts, {
    PreferenceValues? prefs,
    FakeBridgeAdapter? backend,
    ThemeMode theme = ThemeMode.light,
    bool desktop = false,
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = desktop
        ? const Size(2160, 1600)
        : const Size(786, 1704);
    if (!desktop) {
      tester.view.padding = const FakeViewPadding(top: 108, bottom: 68);
      tester.view.viewPadding = tester.view.padding;
    }
    addTearDown(tester.view.reset);
    if (output != null) {
      await loadStoreFonts(tester);
      UbaaTheme.debugFontFamily = storeFontFamily;
      final shadows = debugDisableShadows;
      debugDisableShadows = false;
      addTearDown(() {
        debugDisableShadows = shadows;
        UbaaTheme.debugFontFamily = null;
      });
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: screen,
        child: UbaaFlutterApp(
          backend: backend ?? FakeBridgeAdapter(),
          localAccountStore: accounts,
          preferenceValues: prefs ?? MemoryPreferenceValues(),
          initialThemeMode: theme,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> dump(WidgetTester tester, String name) async {
    if (output == null) return;
    await tester.runAsync(() async {
      await precacheImage(
        const ResizeImage(
          AssetImage('assets/icons/app_icon.png', package: 'ubaa_app'),
          width: 144,
        ),
        tester.element(find.byType(UbaaLoginView)),
      );
    });
    await tester.pumpAndSettle();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(screen),
    );
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        await File('$output/$name.png').writeAsBytes(data.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<LocalAccountStore> two() async {
    final accounts = MemoryLocalAccountStore();
    await accounts.activate('20240002', 'synthetic-b', displayName: '周明远');
    await accounts.signOut();
    await accounts.activate('20250001', 'synthetic-a', displayName: '林晓');
    await accounts.signOut();
    return accounts;
  }

  testWidgets('没有保存的账号时直接显示表单', (tester) async {
    await mount(tester, MemoryLocalAccountStore());
    expect(find.text('已保存的账号'), findsNothing);
    expect(find.byType(TextField), findsNWidgets(2));
    await dump(tester, 'login_empty_form');
  });
  testWidgets('已保存账号登录须先同意新版隐私政策，密码不进入表单', (tester) async {
    final accounts = await two();
    final prefs = MemoryPreferenceValues();
    await prefs.write(acceptedPrivacyVersionKey, '1');
    final bridge = FakeBridgeAdapter();
    await mount(tester, accounts, prefs: prefs, backend: bridge);
    expect(find.text('林晓'), findsOneWidget);
    expect(find.text('20240002'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await dump(tester, 'login_saved_accounts');
    await tester.tap(find.text('登录其他账号'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.widgetWithText(TextField, '密码'))
          .controller!
          .text,
      isEmpty,
    );
    await tester.tap(find.text('返回已保存的账号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('林晓'));
    await tester.pumpAndSettle();
    expect(accounts.activeAccountId, isNull);
    expect(bridge.openedPreAuthClients.single.savedSession, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, '同意'));
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(accounts.activeAccount?.username, '20250001');
    expect(accounts.savedAccounts, hasLength(2));
  });
  testWidgets('登录其他账号重新输入相同学号，沿用原账号并更新密码', (tester) async {
    final accounts = await two();
    final id = accounts.savedAccounts.first.id;
    await mount(tester, accounts, prefs: acceptedPrivacyPreferences());
    await tester.tap(find.text('登录其他账号'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '学号'), '20250001');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'changed');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(accounts.activeAccountId, id);
    expect(accounts.savedAccounts, hasLength(2));
    expect(await accounts.schoolPassword(id), 'changed');
  });
  testWidgets('确认移除只清理选中的账号', (tester) async {
    final accounts = await two();
    final prefs = acceptedPrivacyPreferences();
    await DevicePreferences(values: prefs).write('dark');
    await mount(
      tester,
      accounts,
      prefs: prefs,
      theme: ThemeMode.dark,
      desktop: true,
    );
    await tester.tap(find.byTooltip('移除该账号').first);
    await tester.pumpAndSettle();
    await dump(tester, 'login_remove_desktop_dark');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(accounts.savedAccounts, hasLength(2));
    await tester.tap(find.byTooltip('移除该账号').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(find.text('林晓'), findsNothing);
    expect(accounts.savedAccounts.single.username, '20240002');
  });
  testWidgets('Android 解密异常仅在明确确认后调用重置并立即退出临时模式可持久登录', (tester) async {
    var resets = 0;
    final persistent = MemorySecureStorageTransport();
    final prefs = acceptedPrivacyPreferences();
    await DevicePreferences(values: prefs).writeAccent('teal');
    final accounts = LocalAccountStore.ephemeral(
      persistentStorage: SecureStorage(transport: persistent),
      resetAndroid: () async {
        resets++;
      },
    );
    await mount(tester, accounts, prefs: prefs);
    expect(resets, 0);
    expect(accounts.ephemeral, isTrue);
    await dump(tester, 'login_recovery');
    await tester.tap(find.text('重置安全存储'));
    await tester.pumpAndSettle();
    expect(resets, 0);
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(resets, 1);
    expect(accounts.ephemeral, isFalse);
    expect(accounts.resetAndroid, isNull);
    expect(find.text('重置安全存储'), findsNothing);
    expect(await DevicePreferences(values: prefs).readAccent(), isNull);

    // 重置后无需重启应用，立即登录并持久化到真实安全存储。
    await tester.enterText(find.widgetWithText(TextField, '学号'), '20260088');
    await tester.enterText(find.widgetWithText(TextField, '密码'), 'pw-fresh');
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(accounts.ephemeral, isFalse);
    expect(
      persistent.values.keys,
      contains('${SecureStorage.prefix}accounts_index'),
    );
  });
}
