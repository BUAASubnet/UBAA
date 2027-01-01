import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/host.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('宿主所有系统控件使用中文而非仅手写菜单提示', (tester) async {
    await tester.pumpWidget(buildTestHost(backend: FakeBridgeAdapter()));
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
    final client = FakeBridgeSessionClient(accountId: 'fixture-student');
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    Future<void> mount() async {
      await tester.pumpWidget(
        buildTestHost(
          key: const ValueKey<String>('same-host'),
          nativeThemeSync: NativeThemeSync(enabled: true),
          backend: backend,
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount();
    await _login(tester);
    final hostState = tester.state(find.byType(UbaaAppHost));
    await _profile(tester);
    final calls =
        client.fetchedCoreSlots.length + client.fetchedDynamicSlots.length;
    final theme = find.byType(SegmentedButton<ThemeMode>);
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
    expect(
      client.fetchedCoreSlots.length + client.fetchedDynamicSlots.length,
      calls,
    );
    expect(nativeModes, ['system', 'dark', 'light', 'system']);
  });

  testWidgets('设置诊断排障无连接模式，点击重置网络连接与路由状态直连会话重置', (tester) async {
    _setSize(tester);
    final client = FakeBridgeSessionClient();
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'fixture-user',
            username: 'fixture-user',
          ),
        ),
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pumpAndSettle();
    await _profile(tester);
    expect(find.text('连接模式'), findsNothing);

    final resetBtn = find.byKey(
      const ValueKey('settings-reset-network-routing'),
    );
    await tester.scrollUntilVisible(
      resetBtn,
      250,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    expect(resetBtn, findsOneWidget);
    expect(client.resetNetworkRoutingCalls, 0);
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();
    expect(client.resetNetworkRoutingCalls, 1);
  });

  testWidgets('设备主题跨宿主恢复，迟到读取不能覆盖用户选择或通知原生旧值', (tester) async {
    _setSize(tester);
    const channel = MethodChannel('cn.edu.buaa.ubaa/appearance');
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final preferences = acceptedPrivacyPreferences();
    await tester.pumpWidget(
      buildTestHost(
        key: const ValueKey<String>('first-run'),
        preferenceValues: preferences,
        backend: FakeBridgeAdapter(),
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
        backend: FakeBridgeAdapter(),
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
    {
      final modes = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        modes.add(call.arguments);
        return null;
      });
      final delayedPrefs = _DelayedThemePreferences();
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(),
          preferenceValues: delayedPrefs,
          nativeThemeSync: NativeThemeSync(enabled: true),
        ),
      );
      await tester.pumpAndSettle();
      await _login(tester);
      await _profile(tester);
      await _choose(tester, '深色');
      delayedPrefs.theme.complete('light');
      await tester.pumpAndSettle();
      expect(_mode(tester), ThemeMode.dark);
      expect(modes, ['dark']);
    }
  });

  testWidgets('个人页主题色即时生效、写入设备偏好并在新宿主恢复', (tester) async {
    _setSize(tester);
    final preferences = acceptedPrivacyPreferences();
    final accounts = MemoryLocalAccountStore();
    Future<void> mount(String key) async {
      await tester.pumpWidget(
        buildTestHost(
          key: ValueKey<String>(key),
          preferenceValues: preferences,
          backend: FakeBridgeAdapter(
            bootstrapFactory: (_, username) => sampleBootstrapData(
              accountId: username,
              initialPrefs: key == "second" ? {"accent": '"teal"'} : {},
            ),
          ),
          localAccountStore: accounts,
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
    expect(await DevicePreferences(values: preferences).readAccent(), 'teal');

    await tester.pumpWidget(const SizedBox.shrink());
    expect(await accounts.readValue('accent'), 'teal');
    await mount('second');
    expect(
      Theme.of(tester.element(find.byType(UbaaMainShell))).colorScheme.primary,
      UbaaTheme.light(accent: UbaaAccent.teal).colorScheme.primary,
    );
  });

  testWidgets('临时纯内存模式下禁用系统日历且不向磁盘写入主题色/午夜截止投影', (tester) async {
    _setSize(tester);
    final preferences = acceptedPrivacyPreferences();
    final calendar = _SpySystemCalendarGateway();
    final accounts = LocalAccountStore.ephemeral();
    await tester.pumpWidget(
      buildTestHost(
        preferenceValues: preferences,
        backend: FakeBridgeAdapter(),
        localAccountStore: accounts,
        systemCalendarGateway: calendar,
      ),
    );
    await tester.pumpAndSettle();
    await _login(tester);
    await _profile(tester);
    final swatch = find.byKey(const ValueKey('accent-teal'));
    await tester.ensureVisible(swatch);
    await tester.tap(swatch);
    await tester.pumpAndSettle();

    expect(
      Theme.of(tester.element(find.byType(UbaaMainShell))).colorScheme.primary,
      UbaaTheme.light(accent: UbaaAccent.teal).colorScheme.primary,
    );
    expect(await DevicePreferences(values: preferences).readAccent(), isNull);
    expect(
      await DevicePreferences(values: preferences).readAdjustMidnightDeadline(),
      isFalse,
    );
    expect(calendar.calls, 0);
  });
}

final class _SpySystemCalendarGateway implements SystemCalendarGateway {
  int calls = 0;

  @override
  Future<SystemCalendarPermissionStatus> permissionStatus() async {
    calls++;
    return SystemCalendarPermissionStatus.granted;
  }

  @override
  Future<SystemCalendarPermissionStatus> requestPermission() async {
    calls++;
    return SystemCalendarPermissionStatus.granted;
  }

  @override
  Future<void> openAppSettings() async {
    calls++;
  }

  @override
  Future<List<SystemCalendarInfo>> listCalendars() async {
    calls++;
    return const [];
  }

  @override
  Future<String> createCalendar({
    required String name,
    required String accountName,
    String? colorHex,
  }) async {
    calls++;
    return 'cal-1';
  }

  @override
  Future<void> deleteCalendar(String calendarId) async {
    calls++;
  }

  @override
  Future<List<SystemCalendarExistingEvent>> listEvents(
    String calendarId,
    DateTime start,
    DateTime end,
  ) async {
    calls++;
    return const [];
  }

  @override
  Future<String> createEvent(
    String calendarId,
    SystemCalendarEventDraft event,
  ) async {
    calls++;
    return 'evt-1';
  }

  @override
  Future<void> updateEvent(
    String calendarId,
    String eventId,
    SystemCalendarEventDraft event,
  ) async {
    calls++;
  }

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    calls++;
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
  @override
  Future<Set<String>> keys() async => {};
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
