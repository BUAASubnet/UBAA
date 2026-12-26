import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        LibbookAreaDetailKey,
        LibbookAreasKey,
        LibbookLibrariesKey,
        ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('图书馆地图只按typed分区ID打开静态资源，缩放重置不请求业务', (tester) async {
    await _open(tester, '8');
    await tester.ensureVisible(find.text('查看座位分布'));
    await tester.tap(find.text('查看座位分布'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      'assets/libbook_maps/area_8.webp',
    );
    expect((image.image as AssetImage).package, 'ubaa_app');
    expect(find.textContaining('颜色不代表座位可用状态'), findsOneWidget);
    await tester.tap(find.byTooltip('放大'));
    await tester.pumpAndSettle();
    final controller = tester
        .widget<InteractiveViewer>(find.byType(InteractiveViewer))
        .transformationController!;
    expect(controller.value.getMaxScaleOnAxis(), greaterThan(1));
    await tester.tap(find.text('重置'));
    await tester.pumpAndSettle();
    expect(controller.value.getMaxScaleOnAxis(), 1);
    expect(controller.value.getTranslation().x, 0);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('未知分区不能从伪展示编号借用另一张地图', (tester) async {
    await _open(tester, '999');
    expect(find.text('当前分区暂无平面图'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, '查看座位分布'), findsNothing);
  });
}

Future<void> _open(WidgetTester tester, String id) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final client = FakeBridgeSessionClient()
    ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
      LibbookLibrariesKey() => const ReadResult<List<LibBookLibrary>>(
        data: [
          LibBookLibrary(
            id: 'lib1',
            name: '合成馆',
            freeNum: 1,
            totalNum: 1,
            storeys: [
              LibBookStorey(id: 'f1', name: '一层', freeNum: 1, totalNum: 1),
            ],
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      ),
      LibbookAreasKey() => ReadResult<List<LibBookArea>>(
        data: [
          LibBookArea(
            id: id,
            name: '合成分区',
            areaName: '合成馆',
            premisesId: 'lib1',
            storeyId: 'f1',
            freeNum: 1,
            totalNum: 1,
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      ),
      LibbookAreaDetailKey() => ReadResult<LibBookAreaSchedule>(
        data: LibBookAreaSchedule(id: id, name: '合成分区', days: const []),
        resolvedRoute: ConnectionMode.direct,
      ),
      _ => null,
    };
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: ShellFixture(
        initialDestination: UiDestination.campus,
        store: store,
        snapshots: resolvedHomeSnapshots(),
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.libbook);
}
