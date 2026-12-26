import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/libbook/reservation_view.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        DynamicResourceKey,
        LibbookAreaDetailKey,
        LibbookAreasKey,
        LibbookBookingsKey,
        LibbookLibrariesKey,
        LibbookSeatsKey,
        ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('分区刷新期间不使用缓存日期查询座位，刷新成功后使用新日程', (tester) async {
    final queries = <DynamicResourceKey>[];
    final scheduleGate = Completer<void>();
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
                id: 'area-1',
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
          LibbookAreaDetailKey() => () async {
            await scheduleGate.future;
            return const ReadResult<LibBookAreaSchedule>(
              data: LibBookAreaSchedule(
                id: 'area-1',
                name: '分区',
                days: [
                  LibBookDaySchedule(
                    day: '2026-11-16',
                    bookStart: '00:00',
                    bookEnd: '23:59',
                    bookClose: '23:59',
                    timeSlots: [
                      LibBookTimeSlot(
                        id: 'current-slot',
                        start: '08:00',
                        end: '10:00',
                        label: '上午',
                      ),
                    ],
                  ),
                ],
              ),
              resolvedRoute: ConnectionMode.direct,
            );
          }(),
          LibbookSeatsKey() => const ReadResult<List<LibBookSeat>>(
            data: <LibBookSeat>[],
            resolvedRoute: ConnectionMode.direct,
          ),
          _ => null,
        };
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(store: store, cacheEpoch: 0),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(queries.whereType<LibbookSeatsKey>(), isEmpty);

    scheduleGate.complete();
    await tester.pumpAndSettle();
    final seatKey = queries.whereType<LibbookSeatsKey>().single;
    expect(seatKey.day, '2026-11-16');
    expect(seatKey.segment, 'current-slot');
  });

  testWidgets('分区刷新失败后不自动查询旧日期座位', (tester) async {
    final queries = <DynamicResourceKey>[];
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
                id: 'area-1',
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
          LibbookAreaDetailKey() => throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '读取失败',
            message: '读取失败',
            retryable: true,
          ),
          _ => null,
        };
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(store: store, cacheEpoch: 0),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(queries.whereType<LibbookSeatsKey>(), isEmpty);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('图书馆已保存座位不可准备预约，仅允许完整在线结果', (tester) async {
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
        LibbookAreasKey() => const ReadResult<List<LibBookArea>>(
          data: [
            LibBookArea(
              id: 'area-1',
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
        LibbookAreaDetailKey() => const ReadResult<LibBookAreaSchedule>(
          data: LibBookAreaSchedule(
            id: 'area-1',
            name: '分区',
            days: [
              LibBookDaySchedule(
                day: '2026-12-22',
                bookStart: '00:00',
                bookEnd: '23:59',
                bookClose: '23:59',
                timeSlots: [
                  LibBookTimeSlot(
                    id: 'slot1',
                    start: '08:00',
                    end: '22:00',
                    label: '全天',
                  ),
                ],
              ),
            ],
          ),
          resolvedRoute: ConnectionMode.direct,
        ),
        LibbookSeatsKey() => ReadResult<List<LibBookSeat>>(
          data: const [
            LibBookSeat(
              id: 's1',
              name: '合成座位甲',
              no: 'A1',
              status: 1,
              statusName: '空闲',
              reserveEligibility: ActionEligibility.allowed,
              reserveTarget: 's1',
            ),
          ],
          resolvedRoute: ConnectionMode.direct,
          evidence: DataEvidence(
            accountId: 'student',
            origin: DataOrigin.persisted,
            fetchedAt: DateTime.utc(2026, 12, 22),
            complete: true,
            savedForOffline: true,
          ),
        ),
        _ => null,
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    var reserveCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookReservationView(
            store: store,
            cacheEpoch: 0,
            onReserve: (_) async {
              reserveCalls++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('A1'), findsOneWidget);
    await tester.tap(find.text('A1'));
    await tester.pumpAndSettle();
    expect(find.text('预约此座位'), findsNothing);
    expect(reserveCalls, 0);
  });

  testWidgets('图书馆座位退出再进后仍可选择校区、楼层与分区，切到预约记录清除楼馆选择', (tester) async {
    final queries = <DynamicResourceKey>[];
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        queries.add(key);
        return switch (key) {
          LibbookLibrariesKey() => const ReadResult<List<LibBookLibrary>>(
            data: [
              LibBookLibrary(
                id: 'lib1',
                name: '学院路校区图书馆',
                freeNum: 2,
                totalNum: 4,
                storeys: [
                  LibBookStorey(id: 'f1', name: '一层', freeNum: 1, totalNum: 2),
                  LibBookStorey(id: 'f2', name: '二层', freeNum: 1, totalNum: 2),
                ],
              ),
              LibBookLibrary(
                id: 'lib2',
                name: '沙河校区图书馆',
                freeNum: 3,
                totalNum: 5,
                storeys: [
                  LibBookStorey(
                    id: 'sf1',
                    name: '东区一层',
                    freeNum: 3,
                    totalNum: 5,
                  ),
                ],
              ),
            ],
            resolvedRoute: ConnectionMode.direct,
          ),
          LibbookAreasKey(:final premisesId, :final storeyId) =>
            ReadResult<List<LibBookArea>>(
              data: [
                LibBookArea(
                  id: 'area-$premisesId-$storeyId',
                  name: '自习区',
                  areaName: '自习区',
                  premisesId: premisesId,
                  storeyId: storeyId ?? '',
                  freeNum: 1,
                  totalNum: 2,
                ),
              ],
              resolvedRoute: ConnectionMode.direct,
            ),
          LibbookAreaDetailKey(:final areaId) =>
            ReadResult<LibBookAreaSchedule>(
              data: LibBookAreaSchedule(
                id: areaId,
                name: '自习区',
                days: const [
                  LibBookDaySchedule(
                    bookStart: '00:00',
                    bookEnd: '23:59',
                    bookClose: '23:59',
                    day: '2026-12-22',
                    timeSlots: [
                      LibBookTimeSlot(
                        id: 'slot1',
                        start: '08:00',
                        end: '22:00',
                        label: '全天',
                      ),
                    ],
                  ),
                ],
              ),
              resolvedRoute: ConnectionMode.direct,
            ),
          LibbookSeatsKey() => const ReadResult<List<LibBookSeat>>(
            data: [
              LibBookSeat(
                id: 'seat-1',
                name: '001',
                no: '001',
                status: 1,
                statusName: '空闲',
                reserveEligibility: ActionEligibility.allowed,
                reserveTarget: 'seat-1',
              ),
            ],
            resolvedRoute: ConnectionMode.direct,
          ),
          LibbookBookingsKey(:final page, :final limit) =>
            ReadResult<LibBookBookingsPage>(
              data: LibBookBookingsPage(
                complete: true,
                bookings: const [],
                page: page,
                limit: limit,
                total: 0,
              ),
              resolvedRoute: ConnectionMode.direct,
              pagination: PageInfo(page: page, size: limit, total: 0),
            ),
          _ => null,
        };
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
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('libbook-library')), findsOneWidget);
    expect(find.text('一层 · 空 1/2'), findsOneWidget);
    expect(find.text('二层 · 空 1/2'), findsOneWidget);
    expect(find.text('自习区 · 空 1/2'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('libbook-library')), findsOneWidget);
    expect(find.text('一层 · 空 1/2'), findsOneWidget);
    expect(find.text('二层 · 空 1/2'), findsOneWidget);
    expect(find.text('自习区 · 空 1/2'), findsOneWidget);
    expect(find.text('001'), findsOneWidget);

    queries.clear();
    await tester.tap(find.text('二层 · 空 1/2'));
    await tester.pumpAndSettle();
    expect(
      queries.any(
        (q) =>
            q is LibbookAreasKey &&
            q.premisesId == 'lib1' &&
            q.storeyId == 'f2',
      ),
      isTrue,
    );

    queries.clear();
    await tester.tap(find.byKey(const ValueKey('libbook-library')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '沙河'));
    await tester.pumpAndSettle();
    expect(
      queries.any(
        (q) =>
            q is LibbookAreasKey &&
            q.premisesId == 'lib2' &&
            q.storeyId == 'sf1',
      ),
      isTrue,
    );
    expect(find.text('东区一层 · 空 3/5'), findsOneWidget);

    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('libbook-library')), findsNothing);
  });
}
