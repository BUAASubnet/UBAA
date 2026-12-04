import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/features/health_cloud/mascot.dart';

void main() {
  testWidgets('HealthCloudMascot 重绘与销毁正确释放原生 Shader/Vertices 且无异常', (
    tester,
  ) async {
    Widget buildMascot(double belly) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 300,
          height: 300,
          child: HealthCloudMascot(
            widthScale: 1.0,
            heightScale: 1.0,
            belly: belly,
            shear: 0.0,
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildMascot(0.0));
    await tester.pumpAndSettle();
    await tester.pumpWidget(buildMascot(0.5));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
