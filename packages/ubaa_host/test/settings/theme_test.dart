import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/ubaa_host.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_test_support/privacy.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('宿主所有系统控件使用中文而非仅手写菜单提示', (tester) async {
    await tester.pumpWidget(
      buildTestHost(
        backend: _CountingBackend(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(UbaaLoginView));
    expect(Localizations.localeOf(context), const Locale('zh', 'CN'));
    final labels = MaterialLocalizations.of(context);
    expect(labels.openAppDrawerTooltip, '打开导航菜单');
    expect(labels.cancelButtonLabel, '取消');
    expect(labels.datePickerHelpText, '选择日期');
  });
  testWidgets('个人页主题选择在本次宿主运行中保持且导航重建不查询', (tester) async {
    _setSize(tester);
    const channel = MethodChannel('cn.edu.buaa.ubaa/appearance');
    final nativeModes = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'setThemeMode');
      nativeModes.add(call.arguments);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final backend = _CountingBackend();
    final vault = MemoryCredentialVault();
    Future<void> mount() async {
      await tester.pumpWidget(
        buildTestHost(
          key: const ValueKey<String>('same-host'),
          nativeThemeSync: NativeThemeSync(enabled: true),
          backend: backend,
          credentialVault: vault,
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount();
    await _login(tester);
    final calls = backend.featureLoads;
    final hostState = tester.state(find.byType(UbaaAppHost));
    await _profile(tester);
    final theme = find.byType(SegmentedButton<ThemeMode>);
    // 旧宿主没有主题选择；此断言应先产生功能缺失 RED。
    expect(theme, findsOneWidget);
    expect(
      tester.widget<SegmentedButton<ThemeMode>>(theme).selected.single,
      ThemeMode.system,
    );
    await _choose(tester, '深色');
    expect(_mode(tester), ThemeMode.dark);
    expect(
      Theme.of(tester.element(find.byType(UbaaMainShell))).brightness,
      Brightness.dark,
    );

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(NavigationDestination, '首页'));
    await tester.pumpAndSettle();
    expect(_mode(tester), ThemeMode.dark);
    await _profile(tester);
    await mount();
    expect(tester.state(find.byType(UbaaAppHost)), same(hostState));
    expect(_mode(tester), ThemeMode.dark);
    expect(
      tester.widget<SegmentedButton<ThemeMode>>(theme).selected.single,
      ThemeMode.dark,
    );
    await _choose(tester, '浅色');
    expect(_mode(tester), ThemeMode.light);
    expect(
      Theme.of(tester.element(find.byType(UbaaMainShell))).brightness,
      Brightness.light,
    );
    await _choose(tester, '跟随系统');
    expect(_mode(tester), ThemeMode.system);
    expect(backend.featureLoads, calls);
    expect(nativeModes, ['system', 'dark', 'light', 'system']);
  });

  testWidgets('设备主题跨宿主恢复，迟到读取不能覆盖用户选择或通知原生旧值', (tester) async {
    _setSize(tester);
    final preferences = acceptedPrivacyPreferences();
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey<String>('first-run'),
        preferenceValues: preferences,
        backend: _CountingBackend(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    await _login(tester);
    await _profile(tester);
    expect(find.byType(SegmentedButton<ThemeMode>), findsOneWidget);
    await _choose(tester, '深色');
    expect(_mode(tester), ThemeMode.dark);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey<String>('second-run'),
        preferenceValues: preferences,
        backend: _CountingBackend(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(UbaaLoginView), findsOneWidget);
    expect(_mode(tester), ThemeMode.dark);
    await _login(tester);
    await _profile(tester);
    expect(
      tester
          .widget<SegmentedButton<ThemeMode>>(
            find.byType(SegmentedButton<ThemeMode>),
          )
          .selected
          .single,
      ThemeMode.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    // 在同一个测试时钟内继续验证恢复与用户选择的竞争。
    {
      const channel = MethodChannel('cn.edu.buaa.ubaa/appearance');
      final modes = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        modes.add(call.arguments);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final preferences = _DelayedThemePreferences();
      await tester.pumpWidget(
        buildTestHost(
          backend: _CountingBackend(),
          credentialVault: MemoryCredentialVault(),
          preferenceValues: preferences,
          nativeThemeSync: NativeThemeSync(enabled: true),
        ),
      );
      await tester.pumpAndSettle();
      await _login(tester);
      await _profile(tester);
      await _choose(tester, '深色');
      preferences.theme.complete('light');
      await tester.pumpAndSettle();
      expect(_mode(tester), ThemeMode.dark);
      expect(modes, ['dark']);
    }
  });

  testWidgets('个人页主题色即时生效、写入设备偏好并在新宿主恢复', (tester) async {
    _setSize(tester);
    final preferences = acceptedPrivacyPreferences();
    Future<void> mount(String key) async {
      await tester.pumpWidget(
        buildTestHost(
          key: ValueKey<String>(key),
          preferenceValues: preferences,
          backend: _CountingBackend(),
          credentialVault: MemoryCredentialVault(),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount('first');
    await _login(tester);
    await _profile(tester);
    Color primary() => Theme.of(
      tester.element(find.byType(UbaaMainShell)),
    ).colorScheme.primary;
    expect(primary(), UbaaTheme.light().colorScheme.primary);
    final swatch = find.byKey(const ValueKey('accent-teal'));
    await tester.ensureVisible(swatch);
    await tester.tap(swatch);
    await tester.pumpAndSettle();
    expect(
      primary(),
      UbaaTheme.light(accent: UbaaAccent.teal).colorScheme.primary,
    );
    expect(
      tester.getSemantics(swatch),
      matchesSemantics(
        label: '青碧',
        isSelected: true,
        isButton: true,
        hasTapAction: true,
        hasSelectedState: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    expect(
      await ThemePreferenceStore(values: preferences).readAccent(),
      'teal',
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await mount('second');
    expect(
      Theme.of(tester.element(find.byType(UbaaLoginView))).colorScheme.primary,
      UbaaTheme.light(accent: UbaaAccent.teal).colorScheme.primary,
    );
  });
}

class _CountingBackend extends DemoBackend {
  _CountingBackend() : super(loginDelay: Duration.zero);
  int featureLoads = 0;
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) {
    featureLoads++;
    return super.loadFeature(feature);
  }
}

void _setSize(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(599, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ThemeMode? _mode(WidgetTester tester) =>
    tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode;

Future<void> _login(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField).at(0), 'fixture-student');
  await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '登录'));
  await tester.pumpAndSettle();
  expect(find.byType(UbaaMainShell), findsOneWidget);
}

Future<void> _profile(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('tab-我的')));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.byKey(const ValueKey('me-settings')),
    250,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.tap(find.byKey(const ValueKey('me-settings')));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(find.text(label).last);
  await tester.pumpAndSettle();
}

class _DelayedThemePreferences implements PreferenceValues {
  final theme = Completer<String?>();
  final other = acceptedPrivacyPreferences();
  @override
  Future<String?> read(String key) =>
      key == 'flutter.ubaa.preferences.theme' ? theme.future : other.read(key);
  @override
  Future<void> write(String key, String value) => other.write(key, value);
  @override
  Future<void> remove(String key) => other.remove(key);
}
