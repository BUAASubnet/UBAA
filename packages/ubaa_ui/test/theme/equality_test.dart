import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/theme.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  test('相同参数构建的 UbaaTheme.light / dark 满足相等性并复用实例', () {
    for (final accent in UbaaAccent.values) {
      final lightA = UbaaTheme.light(accent: accent);
      final lightB = UbaaTheme.light(accent: accent);
      expect(lightA, equals(lightB), reason: 'light ${accent.name}');
      expect(identical(lightA, lightB), isTrue, reason: 'light ${accent.name}');

      final darkA = UbaaTheme.dark(accent: accent);
      final darkB = UbaaTheme.dark(accent: accent);
      expect(darkA, equals(darkB), reason: 'dark ${accent.name}');
      expect(identical(darkA, darkB), isTrue, reason: 'dark ${accent.name}');

      expect(lightA, isNot(equals(darkA)));

      // 未命中缓存时结构相等性依然成立（含 _AppleSwitchAdaptation 与 _NavigationBarLabelStyle）
      final uncachedLightA = UbaaTheme.buildUncachedForTest(
        Brightness.light,
        accent: accent,
      );
      final uncachedLightB = UbaaTheme.buildUncachedForTest(
        Brightness.light,
        accent: accent,
      );
      expect(identical(uncachedLightA, uncachedLightB), isFalse);
      expect(uncachedLightA, equals(uncachedLightB));
      expect(uncachedLightA.hashCode, equals(uncachedLightB.hashCode));

      final uncachedDarkA = UbaaTheme.buildUncachedForTest(
        Brightness.dark,
        accent: accent,
      );
      final uncachedDarkB = UbaaTheme.buildUncachedForTest(
        Brightness.dark,
        accent: accent,
      );
      expect(uncachedDarkA, equals(uncachedDarkB));
      expect(uncachedDarkA.hashCode, equals(uncachedDarkB.hashCode));
    }
    expect(
      UbaaTheme.light(accent: UbaaAccent.blue),
      isNot(equals(UbaaTheme.light(accent: UbaaAccent.teal))),
    );
  });

  test('debugFontFamily 变更时主题缓存区分字体族', () {
    final previous = UbaaTheme.debugFontFamily;
    addTearDown(() => UbaaTheme.debugFontFamily = previous);
    UbaaTheme.debugFontFamily = 'FontA';
    final a = UbaaTheme.light();
    UbaaTheme.debugFontFamily = 'FontB';
    final b = UbaaTheme.light();
    expect(a, isNot(equals(b)));
    expect(a.appBarTheme.titleTextStyle?.fontFamily, 'FontA');
    expect(b.appBarTheme.titleTextStyle?.fontFamily, 'FontB');
  });

  test('defaultTargetPlatform 变更时主题缓存区分目标平台', () {
    final previous = debugDefaultTargetPlatformOverride;
    addTearDown(() => debugDefaultTargetPlatformOverride = previous);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final mac = UbaaTheme.light();
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final ios = UbaaTheme.light();
    expect(mac.platform, TargetPlatform.macOS);
    expect(ios.platform, TargetPlatform.iOS);
    expect(mac, isNot(equals(ios)));
  });

  testWidgets('同参数主题触发宿主重建时不触发 AnimatedTheme 插值动画', (tester) async {
    var builds = 0;
    Widget buildApp(ThemeData theme) => MaterialApp(
      theme: theme,
      home: Builder(
        builder: (context) {
          builds++;
          Theme.of(context);
          return const SizedBox.shrink();
        },
      ),
    );

    await tester.pumpWidget(buildApp(UbaaTheme.light(accent: UbaaAccent.teal)));
    expect(builds, 1);

    await tester.pumpWidget(buildApp(UbaaTheme.light(accent: UbaaAccent.teal)));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 50));
    expect(builds, 2);
  });
}
