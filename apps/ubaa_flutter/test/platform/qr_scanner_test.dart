import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_flutter/flutter_qr_scanner.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  test('三个桌面平台使用系统文件选择器', () {
    for (final os in ['macos', 'windows', 'linux']) {
      expect(
        createFlutterQrScanner(
          GlobalKey<NavigatorState>(),
          operatingSystem: os,
        ),
        isA<DesktopFileQrScanner>(),
      );
    }
  });

  testWidgets('移动扫码直接打开全屏扫描页，关闭返回取消', (tester) async {
    for (final os in ['android', 'ios']) {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(navigatorKey: navigator, home: const Scaffold()),
      );
      final scanner = createFlutterQrScanner(navigator, operatingSystem: os);
      final result = scanner.scan();
      await tester.pumpAndSettle();
      expect(find.text('扫描上课二维码'), findsOneWidget);
      expect(find.text('从相册选图'), findsOneWidget);
      expect(find.byTooltip('打开手电筒'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
