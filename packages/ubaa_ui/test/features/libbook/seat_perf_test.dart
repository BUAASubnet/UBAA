import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/libbook/reservation_flow.dart';

void main() {
  testWidgets('图书馆座位图使用 SliverGrid 懒加载且 O(N) 过滤重复座位', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    const seatCount = 200;
    final details = <FeatureDetail>[
      for (var i = 0; i < seatCount; i++)
        FeatureDetail(
          title: '座位-$i',
          presentation: LibbookSeatPresentation(
            id: i < 2 ? 'dup-seat' : 'seat-$i',
            name: '座位-$i',
            number: 'S$i',
            statusName: '空闲',
            areaId: 'area-1',
            queryDate: '2026-09-04',
            segment: 'seg-1',
            startTime: '08:00',
            endTime: '22:00',
            status: 1,
          ),
          actions: [
            LibbookReserveAction(
              seatId: i < 2 ? 'dup-seat' : 'seat-$i',
              areaId: 'area-1',
              day: '2026-09-04',
              segment: 'seg-1',
              startTime: '08:00',
              endTime: '22:00',
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationFlow(
            snapshot: FeatureSnapshot(
              feature: FeatureId.libbook,
              status: FeatureLoadStatus.success,
              details: details,
            ),
            query: FeatureQuery(
              view: FeatureQueryView.libbookSeats,
              areaId: 'area-1',
              date: DateTime(2026, 9, 4),
              segment: 'seg-1',
              startTime: '08:00',
              endTime: '22:00',
            ),
            cacheEpoch: 0,
            fallback: const SizedBox(),
            onQuery: (_) async {},
            onReserve: (_) async => null,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 不应使用 shrinkWrap GridView，且首屏只构建视口附近座位。
    expect(find.byType(GridView), findsNothing);
    expect(find.text('S2'), findsOneWidget);
    expect(find.text('S199'), findsNothing);
    expect(find.byType(Card).evaluate().length, lessThan(100));

    // 重复座位 id 不允许点击预约，唯一座位允许点击预约。
    final dupInkWell = tester.widget<InkWell>(
      find.ancestor(of: find.text('S0'), matching: find.byType(InkWell)),
    );
    expect(dupInkWell.onTap, isNull);
    final okInkWell = tester.widget<InkWell>(
      find.ancestor(of: find.text('S2'), matching: find.byType(InkWell)),
    );
    expect(okInkWell.onTap, isNotNull);

    // 滚动到底部可见末尾座位。
    await tester.scrollUntilVisible(find.text('S199'), 500);
    await tester.pumpAndSettle();
    expect(find.text('S199'), findsOneWidget);
  });
}
