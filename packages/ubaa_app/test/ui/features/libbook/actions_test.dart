import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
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

import 'package:ubaa_app/src/ui/features/libbook/page.dart';
import 'package:ubaa_app/src/ui/features/libbook/bookings_view.dart';
import 'package:ubaa_app/src/ui/shared/infinite_scroll.dart';
import '../../support/write_harness.dart';

ResourceStore _libbookStore({
  List<LibBookSeat> seats = const [],
  List<LibBookBooking> bookings = const [],
  int bookingsPage = 1,
  int bookingsLimit = 20,
}) {
  final client = FakeBridgeSessionClient(accountId: 'student')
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
            id: 'area-result-safe',
            name: '自习区',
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
          id: 'area-result-safe',
          name: '自习区',
          days: [
            LibBookDaySchedule(
              day: '2026-09-04',
              bookStart: '00:00',
              bookEnd: '23:59',
              bookClose: '23:59',
              timeSlots: [
                LibBookTimeSlot(
                  id: 'segment-result-safe',
                  start: '08:00',
                  end: '10:00',
                  label: '上午',
                ),
              ],
            ),
          ],
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
      LibbookSeatsKey() => ReadResult<List<LibBookSeat>>(
        data: seats,
        resolvedRoute: ConnectionMode.direct,
      ),
      LibbookBookingsKey() => ReadResult<LibBookBookingsPage>(
        data: LibBookBookingsPage(
          complete: true,
          bookings: bookings,
          page: bookingsPage,
          limit: bookingsLimit,
          total: bookings.length,
        ),
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(
          page: bookingsPage,
          size: bookingsLimit,
          total: bookings.length,
        ),
      ),
      _ => null,
    };
  return ResourceStore(client: client);
}

ReadResult<LibBookBookingsPage> _bookings(
  int page,
  String label, {
  int total = 2,
}) => ReadResult(
  data: LibBookBookingsPage(
    complete: true,
    bookings: [
      LibBookBooking(
        id: 'b$page',
        nameMerge: '$label$page',
        areaName: '自习区',
        seatNo: 'A$page',
        day: '2026-09-04',
        beginTime: '08:00',
        endTime: '10:00',
        status: 1,
        statusName: '有效',
        cancelEligibility: ActionEligibility.allowed,
        cancelTarget: 'b$page',
      ),
    ],
    page: page,
    limit: 1,
    total: total,
  ),
  pagination: PageInfo(page: page, size: 1, total: total),
);
void main() {
  testWidgets('预约回执结果未知时核对尚未打开的预约记录', (tester) async {
    final store = _libbookStore(
      seats: const [
        LibBookSeat(
          id: 'seat',
          name: '合成座位',
          no: 'A1',
          status: 1,
          statusName: '空闲',
          reserveEligibility: ActionEligibility.allowed,
          reserveTarget: 'seat',
        ),
      ],
    );
    addTearDown(store.dispose);
    var writes = 0;
    await _pumpLibbookShell(
      tester,
      store: store,
      onReserve: (_) async {
        writes++;
        return const ActionResult(
          operation: WriteOperation.libbookReserve,
          success: false,
          message: '请核对预约记录',
          issue: UiError(
            code: UbaaErrorCode.outcomeUnknown,
            title: '结果未知',
            message: '请核对预约记录',
          ),
        );
      },
    );
    await tester.tap(find.text('A1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约此座位'));
    await tester.pumpAndSettle();
    final client = store.activeBridgeClient! as FakeBridgeSessionClient;
    expect(client.fetchedDynamicSlots.whereType<LibbookBookingsKey>(), [
      const LibbookBookingsKey(),
    ]);
    expect(writes, 1);
  });

  testWidgets('切换到我的预约后保留新分段的刷新回调和同步槽位', (tester) async {
    final store = _libbookStore();
    addTearDown(store.dispose);
    Future<void> Function()? refresh;
    Object? sync;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: LibbookPage(
            store: store,
            cacheEpoch: 0,
            onRegisterRefresh: (value) => refresh = value,
            onSyncSlotChanged: (value) => sync = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    final slot = store.dynamicSlot<ReadResult<LibBookBookingsPage>>(
      const LibbookBookingsKey(),
    );
    expect(sync, same(slot));
    final before = slot.value.data;
    await refresh!();
    await tester.pumpAndSettle();
    expect(slot.value.data, isNot(same(before)));
  });

  testWidgets('第二页只接受本次读取结果，写后重新核对首页与续页', (tester) async {
    final gate = Completer<void>();
    final reads = <int>[];
    var changed = false;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        final page = (key as LibbookBookingsKey).page;
        reads.add(page);
        if (page == 2) await gate.future;
        return _bookings(page, changed ? '核对' : '在线');
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store
        .dynamicSlot<ReadResult<LibBookBookingsPage>>(
          const LibbookBookingsKey(page: 2, limit: 1),
        )
        .seed(_bookings(2, '旧'), updatedAt: DateTime.now(), stale: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: LibbookBookingsView(store: store, cacheEpoch: 0, pageSize: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (!reads.contains(2)) {
      unawaited(
        tester
            .widget<InfiniteScroll>(find.byType(InfiniteScroll))
            .onLoadMore!(),
      );
      await tester.pump();
    }
    expect(reads, [1, 2]);
    expect(find.text('旧2'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('在线2'), findsOneWidget);
    changed = true;
    store.invalidateDynamicMatching('libbook');
    await tester.pumpAndSettle();
    expect(reads, [1, 2, 1, 2]);
    expect(find.text('核对1'), findsOneWidget);
    expect(find.text('核对2'), findsOneWidget);
    expect(find.text('在线1'), findsNothing);
    expect(find.text('列表已更新，请刷新'), findsNothing);
  });

  testWidgets('取消结果未知立即撤下旧资格并只读核对一次', (tester) async {
    var writes = 0;
    final gate = Completer<void>();
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is! LibbookBookingsKey) return null;
        await gate.future;
        return _bookings(1, '核对', total: 1);
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final slot = store.dynamicSlot<ReadResult<LibBookBookingsPage>>(
      const LibbookBookingsKey(),
    );
    slot.seed(_bookings(1, '取消前', total: 1), updatedAt: DateTime.now());
    await _pumpLibbookShell(
      tester,
      store: store,
      bookingsTab: true,
      onCancel: (_) async {
        writes++;
        throw const UiError(
          code: UbaaErrorCode.outcomeUnknown,
          title: '结果未知',
          message: '请核对预约记录',
        );
      },
    );
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(slot.value.canExecuteWrites, isFalse);
    expect(slot.value.isBusy, isTrue);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('核对1'), findsOneWidget);
    expect(
      client.fetchedDynamicSlots.whereType<LibbookBookingsKey>(),
      hasLength(1),
    );
    expect(writes, 1);
  });

  testWidgets('图书馆预约 denied unknown 或 target 缺失时默认拒绝', (tester) async {
    var reserveCalls = 0;
    final store = _libbookStore(
      seats: const [
        LibBookSeat(
          id: 'seat-missing',
          name: '缺失 target 座位',
          no: 'M1',
          status: 1,
          statusName: '空闲',
          reserveEligibility: ActionEligibility.allowed,
        ),
        LibBookSeat(
          id: 'seat-denied',
          name: 'denied 座位',
          no: 'D1',
          status: 1,
          statusName: '空闲',
          reserveEligibility: ActionEligibility.denied,
          reserveTarget: 'seat-denied',
        ),
        LibBookSeat(
          id: 'seat-unknown',
          name: 'unknown 座位',
          no: 'U1',
          status: 1,
          statusName: '空闲',
          reserveEligibility: ActionEligibility.unknown,
          reserveTarget: 'seat-unknown',
        ),
      ],
    );
    addTearDown(store.dispose);
    await _pumpLibbookShell(
      tester,
      store: store,
      onReserve: (_) async {
        reserveCalls++;
        throw StateError('不应调用图书馆预约');
      },
    );

    for (final no in ['M1', 'D1', 'U1']) {
      await tester.tap(find.text(no));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    }
    expect(reserveCalls, 0);
  });

  testWidgets('图书馆预约明确业务失败防重入且不刷新', (tester) async {
    var reserveCalls = 0;
    var refreshCalls = 0;
    final submit = Completer<ActionResult>();
    final store = _libbookStore(
      seats: const [
        LibBookSeat(
          id: 'seat-1',
          name: '图书馆预约结果座位',
          no: 'A1',
          status: 1,
          statusName: '空闲',
          reserveEligibility: ActionEligibility.allowed,
          reserveTarget: 'seat-result-safe',
        ),
      ],
    );
    addTearDown(store.dispose);
    await _pumpLibbookShell(
      tester,
      store: store,
      onReserve: (action) {
        reserveCalls++;
        expect(action.areaId, 'area-result-safe');
        expect(action.seatId, 'seat-result-safe');
        expect(action.day, '2026-09-04');
        expect(action.segment, 'segment-result-safe');
        expect(action.startTime, '08:00');
        expect(action.endTime, '10:00');
        return submit.future;
      },
      onRefresh: (_) async => refreshCalls++,
    );

    await tester.tap(find.text('A1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约此座位'));
    await tester.pump();
    expect(reserveCalls, 1);
    submit.complete(
      const ActionResult(
        operation: WriteOperation.libbookReserve,
        success: false,
        message: '预约未完成',
      ),
    );
    await tester.pumpAndSettle();

    expect(reserveCalls, 1);
    expect(refreshCalls, 0);
    expect(find.text('预约未完成'), findsOneWidget);
    expect(find.text('图书馆预约已提交'), findsNothing);
  });

  testWidgets('图书馆取消只消费 typed action 且经前端确认防重入提交一次', (tester) async {
    var cancelCalls = 0;
    var refreshCalls = 0;
    final submit = Completer<ActionResult>();
    final store = _libbookStore(
      bookingsPage: 2,
      bookingsLimit: 10,
      bookings: const [
        LibBookBooking(
          id: 'display-id-wrong',
          nameMerge: '图书馆预约',
          areaName: '自习区',
          seatNo: 'A1',
          day: '2026-09-04',
          beginTime: '08:00',
          endTime: '10:00',
          status: 1,
          statusName: '有效',
          cancelEligibility: ActionEligibility.allowed,
          cancelTarget: 'booking-authority',
        ),
      ],
    );
    addTearDown(store.dispose);
    await _pumpLibbookShell(
      tester,
      store: store,
      bookingsTab: true,
      onCancel: (action) {
        cancelCalls++;
        expect(action.bookingId, 'booking-authority');
        expect(action.page, 2);
        expect(action.limit, 10);
        return submit.future;
      },
      onRefresh: (operation) async {
        refreshCalls++;
        expect(operation, WriteOperation.libbookCancelBooking);
      },
    );

    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    expect(cancelCalls, 0);
    await tester.tap(find.text('保留预约'));
    await tester.pumpAndSettle();
    expect(cancelCalls, 0);
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pump();
    await tester.tap(find.text('取消预约'));
    await tester.pump();
    expect(cancelCalls, 1);
    submit.complete(
      const ActionResult(
        operation: WriteOperation.libbookCancelBooking,
        success: true,
        message: '预约取消已提交',
      ),
    );
    await tester.pumpAndSettle();

    expect(cancelCalls, 1);
    expect(refreshCalls, 1);
    expect(find.text('预约取消已提交'), findsOneWidget);
  });

  testWidgets('图书馆取消 denied unknown 或 target 缺失时默认拒绝', (tester) async {
    var cancelCalls = 0;
    final store = _libbookStore(
      bookings: const [
        LibBookBooking(
          id: 'b-missing',
          nameMerge: '缺失 action 的预约',
          areaName: '自习区',
          seatNo: 'A1',
          day: '2026-09-04',
          beginTime: '08:00',
          endTime: '10:00',
          status: 1,
          statusName: '有效',
          cancelEligibility: ActionEligibility.allowed,
        ),
        LibBookBooking(
          id: 'b-denied',
          nameMerge: 'denied 预约',
          areaName: '自习区',
          seatNo: 'A2',
          day: '2026-09-04',
          beginTime: '08:00',
          endTime: '10:00',
          status: 1,
          statusName: '有效',
          cancelEligibility: ActionEligibility.denied,
          cancelTarget: 'booking-denied',
        ),
        LibBookBooking(
          id: 'b-unknown',
          nameMerge: 'unknown 预约',
          areaName: '自习区',
          seatNo: 'A3',
          day: '2026-09-04',
          beginTime: '08:00',
          endTime: '10:00',
          status: 1,
          statusName: '有效',
          cancelEligibility: ActionEligibility.unknown,
          cancelTarget: 'booking-unknown',
        ),
      ],
    );
    addTearDown(store.dispose);
    await _pumpLibbookShell(
      tester,
      store: store,
      bookingsTab: true,
      onCancel: (_) async {
        cancelCalls++;
        throw StateError('非 allowed action 不应调用取消');
      },
    );

    expect(_actionButtonFor('缺失 action 的预约', '取消预约'), findsNothing);
    expect(_actionButtonFor('denied 预约', '取消预约'), findsNothing);
    final unknown = _actionButtonFor('unknown 预约', '取消预约');
    expect(unknown, findsOneWidget);
    expect(tester.widget<OutlinedButton>(unknown).onPressed, isNull);
    expect(cancelCalls, 0);
  });

  testWidgets('图书馆取消确定业务 false 不刷新也不显示成功', (tester) async {
    var refreshCalls = 0;
    final store = _libbookStore(
      bookings: const [
        LibBookBooking(
          id: 'b-cancel',
          nameMerge: '可取消预约',
          areaName: '自习区',
          seatNo: 'A1',
          day: '2026-09-04',
          beginTime: '08:00',
          endTime: '10:00',
          status: 1,
          statusName: '有效',
          cancelEligibility: ActionEligibility.allowed,
          cancelTarget: 'booking-authority',
        ),
      ],
    );
    addTearDown(store.dispose);
    await _pumpLibbookShell(
      tester,
      store: store,
      bookingsTab: true,
      onCancel: (_) async => const ActionResult(
        operation: WriteOperation.libbookCancelBooking,
        success: false,
        message: '预约取消未完成',
      ),
      onRefresh: (_) async => refreshCalls++,
    );

    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();
    expect(refreshCalls, 0);
    expect(find.text('预约取消未完成'), findsOneWidget);
  });
}

Future<void> _pumpLibbookShell(
  WidgetTester tester, {
  required ResourceStore store,
  bool bookingsTab = false,
  LibbookReserveExecutor? onReserve,
  LibbookCancelExecutor? onCancel,
  Future<void> Function(WriteOperation)? onRefresh,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        store: store,
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onReserveLibbook: onReserve,
        onCancelLibbook: onCancel,
        onWriteCompleted: onRefresh,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await openFeature(tester, FeatureId.libbook);
  await tester.pumpAndSettle();
  if (bookingsTab) {
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
  }
}

Finder _actionButtonFor(String title, String label) {
  final card = find.ancestor(of: find.text(title), matching: find.byType(Card));
  return find.descendant(
    of: card,
    matching: find.widgetWithText(OutlinedButton, label),
  );
}
