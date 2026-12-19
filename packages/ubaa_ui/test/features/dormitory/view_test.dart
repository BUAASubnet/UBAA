import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';
import 'package:ubaa_ui/src/features/dormitory/view.dart';

final class _Service implements DormitoryService {
  _Service(this.snapshot);
  final DormitorySnapshot snapshot;

  @override
  Future<DormitorySnapshot> refresh() async => snapshot;
}

DormitorySnapshot _fixture() => const DormitorySnapshot(
  dormitory: DormitoryInfo(
    campus: '测试校区',
    area: '测试东区',
    building: '测试03公寓',
    floor: '2层',
    room: '250Z',
    bed: '3号床',
    bedCode: 'fixture-bed-code',
  ),
  meters: [
    ElectricityMeter(
      id: 101,
      meterNo: '*0001',
      kind: MeterKind.airConditioning,
      address: '测试房间[空调]',
      remainingKwh: 112,
      unitPriceCents: 48,
      referenceAmountCents: 5376,
      readingTime: '2026-01-02T00:00:00',
    ),
    ElectricityMeter(
      id: 102,
      meterNo: '*0002',
      kind: MeterKind.lighting,
      address: '测试房间[照明]',
      remainingKwh: 188,
      unitPriceCents: 48,
      referenceAmountCents: 9024,
      readingTime: '2026-01-02T00:00:00',
    ),
  ],
  meterNotice: null,
  route: ConnectionMode.direct,
);

void main() {
  testWidgets('宿舍页展示位置和两类电表读数', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DormitoryView(service: _Service(_fixture()))),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.text('3号床'), findsOneWidget);
    expect(find.text('空调电表'), findsOneWidget);
    expect(find.text('照明电表'), findsOneWidget);
    expect(find.text('112 度'), findsOneWidget);
    expect(find.text('188 度'), findsOneWidget);
    expect(find.text('参考金额 ¥53.76'), findsOneWidget);
    expect(find.text('参考金额 ¥90.24'), findsOneWidget);
  });

  testWidgets('校园网格打开宿舍查询', (tester) async {
    var opened = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FeatureGridView(
            snapshots: const {},
            features: const [],
            onFeatureTap: (_) {},
            onRetryFeature: (_) async {},
            onOpenDormitory: () => opened = true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('宿舍查询'));
    expect(opened, isTrue);
  });
}
