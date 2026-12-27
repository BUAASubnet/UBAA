import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/shared/image_viewer.dart'
    show UiZoomController, UiZoomableImage, showUiImageViewer;

void main() {
  testWidgets('全屏图片弹窗铺满视口，避免竖屏放大横图被裁成横条', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () => showUiImageViewer(
                context,
                child: const SizedBox(
                  key: ValueKey('wide-slide'),
                  width: 400,
                  height: 200,
                ),
              ),
              child: const Text('预览'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();

    final viewer = tester.widget<UiZoomableImage>(find.byType(UiZoomableImage));
    expect(viewer.fillViewport, isTrue);
    final ivSize = tester.getSize(find.byType(InteractiveViewer));
    expect(ivSize.height, greaterThan(600));
  });

  testWidgets('无界高度下双击缩放读取实际渲染尺寸，不产生无穷平移', (tester) async {
    final controller = UiZoomController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: UiZoomableImage(
              controller: controller,
              child: const SizedBox(
                key: ValueKey('zoom-target'),
                width: 300,
                height: 180,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final target = find.byKey(const ValueKey('zoom-target'));
    final tapPoint = tester.getTopLeft(target) + const Offset(200, 120);
    await tester.tapAt(tapPoint);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(tapPoint);
    await tester.pumpAndSettle();

    final matrix = controller.value;
    expect(matrix.getMaxScaleOnAxis(), closeTo(2.5, 0.01));
    final tx = matrix.entry(0, 3);
    final ty = matrix.entry(1, 3);
    expect(tx.isFinite, isTrue);
    expect(ty.isFinite, isTrue);
    // 期望平移以 300x180 实际视口夹紧在 [size*(1-2.5), 0] 之间。
    expect(tx, closeTo(300 / 2 - 200 * 2.5, 1.0));
    expect(ty, closeTo(180 / 2 - 120 * 2.5, 1.0));
  });
}
