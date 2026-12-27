import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/libbook/reservation_view.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        DynamicResourceKey,
        LibbookAreaDetailKey,
        LibbookAreasKey,
        LibbookLibrariesKey,
        LibbookSeatsKey,
        ResourceStore;
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

ResourceStore _buildWindowStore(
  List<DynamicResourceKey> queries, {
  (String?, String?, String?) window = ('08:30', '23:00', '23:59'),
}) {
  final client = FakeBridgeSessionClient()
    ..onFetchDynamicSlot = (key, _, _) async {
      queries.add(key);
      return switch (key) {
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
        LibbookAreasKey() => const ReadResult<List<LibBookArea>>(
          data: [
            LibBookArea(
              id: 'a1',
              name: '分区',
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
          data: LibBookAreaSchedule(
            id: 'a1',
            name: '分区',
            days: [
              LibBookDaySchedule(
                day: '2026-11-17',
                bookStart: window.$1,
                bookEnd: window.$2,
                bookClose: window.$3,
                timeSlots: const [
                  LibBookTimeSlot(
                    id: 'slot',
                    start: '07:00',
                    end: '23:00',
                    label: '全天',
                  ),
                ],
              ),
            ],
          ),
          resolvedRoute: ConnectionMode.direct,
        ),
        LibbookSeatsKey() => ReadResult<List<LibBookSeat>>(
          data: [
            for (var i = 1; i <= 175; i++)
              LibBookSeat(
                id: 's$i',
                name: '座位 $i',
                no: i.toString().padLeft(3, '0'),
                status: 1,
                statusName: '空闲',
                reserveEligibility: ActionEligibility.allowed,
                reserveTarget: 's$i',
              ),
          ],
          resolvedRoute: ConnectionMode.direct,
        ),
        _ => null,
      };
    };
  return ResourceStore(client: client);
}

void main() {
  final fixture =
      jsonDecode(
            File(
              '../../fixtures/business_contracts/boundaries.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;
  for (final row in fixture['libbookWindow'] as List) {
    final [
      start as String?,
      end as String?,
      close as String?,
      time as String,
      open as bool,
    ] = row as List;
    testWidgets('预约窗口 $start/$end/$close 在北京时间 $time 是否开放', (tester) async {
      final queries = <DynamicResourceKey>[];
      final now = DateTime.parse('2026-11-17T$time:00+08:00');
      final store = _buildWindowStore(queries, window: (start, end, close));
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LibbookReservationView(
              store: store,
              cacheEpoch: 0,
              now: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('不在预约时间'), open ? findsNothing : findsOneWidget);
      expect(queries.whereType<LibbookSeatsKey>().isNotEmpty, open);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('非预约时段整页提示并停止座位加载，开放后重新读取日程', (tester) async {
    var now = DateTime.utc(2026, 11, 17, 0, 29);
    final queries = <DynamicResourceKey>[];
    final store = _buildWindowStore(queries);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(
            store: store,
            cacheEpoch: 0,
            now: () => now,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('不在预约时间'), findsOneWidget);
    expect(queries.whereType<LibbookSeatsKey>(), isEmpty);
    expect(find.byType(GridView), findsNothing);
    final before = queries.length;
    now = DateTime.utc(2026, 11, 17, 0, 30);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(queries.skip(before), contains(isA<LibbookAreaDetailKey>()));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('预约对话框（宽屏）打开期间到达截止时间会自动关闭并显示整页提示', (tester) async {
    var now = DateTime.utc(2026, 11, 17, 14, 59);
    final queries = <DynamicResourceKey>[];
    final store = _buildWindowStore(queries);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(
            store: store,
            cacheEpoch: 0,
            now: () => now,
            onReserve: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('001'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    now = DateTime.utc(2026, 11, 17, 15, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('不在预约时间'), findsOneWidget);
    expect(find.byType(GridView), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('预约面板（窄屏）打开期间到达截止时间会关闭面板并显示整页提示', (tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var now = DateTime.utc(2026, 11, 17, 14, 59);
    final queries = <DynamicResourceKey>[];
    final store = _buildWindowStore(queries);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(
            store: store,
            cacheEpoch: 0,
            now: () => now,
            onReserve: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('001'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    now = DateTime.utc(2026, 11, 17, 15, 1);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('不在预约时间'), findsOneWidget);
    expect(find.byType(GridView), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('长座位列表点击首个座位立即弹出可见预约面板', (tester) async {
    tester.view.physicalSize = const Size(400, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var calls = 0;
    final queries = <DynamicResourceKey>[];
    final store = _buildWindowStore(queries);
    addTearDown(store.dispose);
    DateTime now() => DateTime.utc(2026, 11, 17, 2);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(
            store: store,
            cacheEpoch: 0,
            now: now,
            onReserve: (_) async {
              calls++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queries.whereType<LibbookSeatsKey>(), hasLength(1));
    await tester.tap(find.text('001'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('预约此座位').hitTestable(), findsOneWidget);
    await tester.tap(find.text('预约此座位'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.byType(BottomSheet), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
