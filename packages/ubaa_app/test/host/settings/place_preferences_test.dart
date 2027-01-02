import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../support/host_harness.dart';

void main() {
  testWidgets('首帧使用账号外观和地点，保存仅改对应字段，退出清空冷启动镜像并保留设备主题', (tester) async {
    final preferences = acceptedPrivacyPreferences();
    final device = DevicePreferences(values: preferences);
    await device.write('dark');
    final accounts = await savedAccounts();
    final backend = FakeBridgeAdapter(
      bootstrapFactory: (_, username) => sampleBootstrapData(
        accountId: username,
        initialPrefs: const {
          'places.libbook': '{"library":"合成馆","area":1}',
          'places.classroom': 'malformed',
          'accent': '"teal"',
          'adjust_midnight_deadline': 'true',
        },
      ),
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: preferences,
      ),
    );
    await tester.pumpAndSettle();
    final host = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell)).host;
    expect(host.placePreferences, {UiPlaceKeys.libbookLibrary: '合成馆'});
    expect(host.appearance.themeMode, ThemeMode.dark);
    expect(host.appearance.adjustMidnightDeadline, isTrue);
    expect(await device.readAccent(), 'teal');
    await host.savePlacePreference!(UiPlaceKeys.libbookArea, '合成分区');
    expect(await accounts.readValue('places.libbook'), {
      'library': '合成馆',
      'area': '合成分区',
    });
    await host.savePlacePreference!(UiPlaceKeys.homeShortcuts, 'demo');
    expect(await accounts.readValue('home_shortcuts'), 'demo');
    await pumpHostLogout(tester, host.logout);
    await tester.pumpAndSettle();
    expect(await device.read(), 'dark');
    expect(await device.readAccent(), isNull);
    expect(
      await preferences.read(
        'flutter.ubaa.preferences.adjust_midnight_deadline',
      ),
      isNull,
    );
    await host.savePlacePreference!(UiPlaceKeys.libbookArea, '过期');
    await accounts.activate('fixture-user', 'pw');
    expect(await accounts.readValue('places.libbook'), {
      'library': '合成馆',
      'area': '合成分区',
    });
  });
}
