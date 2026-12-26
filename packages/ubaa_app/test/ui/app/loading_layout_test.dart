import 'package:ubaa_app/ubaa_app.dart' show LibbookBookingsKey, ResourceStore;
import 'package:ubaa_app/src/ui/features/libbook/bookings_view.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;
import 'package:ubaa_app/src/ui/app/home.dart' show HomeView;
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/resource_page_scaffold.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';

void main() {
  final now = DateTime(2026, 10, 20);
  final evidence = DataEvidence(
    accountId: 'synthetic',
    origin: DataOrigin.online,
    fetchedAt: now,
    complete: true,
    savedForOffline: true,
  );
  for (final (label, updatedAt, sourceEvidence) in [
    ('更新时间', now, null),
    ('证据', null, evidence),
  ]) {
    testWidgets('待办为空时带$label的来源刷新仍显示骨架', (tester) async {
      Future<void> mount(SyncActivity activity) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeView(
              state: HomeState(
                now: now,
                projected: true,
                schedule: const HomeScheduleState(
                  date: '2026-10-20',
                  slot: SlotState(),
                ),
                spocAssignments: SlotState(
                  data: ReadResult(
                    data: const SpocAssignments(
                      termCode: '20261',
                      assignments: [],
                    ),
                    evidence: sourceEvidence,
                  ),
                  updatedAt: updatedAt,
                  activity: activity,
                ),
              ),
              visible: true,
              onFeatureTap: (_) {},
              onRetryFeature: (_) async {},
              onRefresh: () async {},
              onTodoTap: (_) {},
            ),
          ),
        ),
      );

      await mount(SyncActivity.idle);
      await tester.pumpAndSettle();
      expect(find.text('当前没有待办'), findsOneWidget);
      expect(find.byType(LoadingPlaceholder), findsNothing);

      await mount(SyncActivity.userRefreshing);
      await tester.pump();
      expect(find.text('当前没有待办'), findsNothing);
      expect(find.byKey(const ValueKey('home-todos-skeleton')), findsOneWidget);
    });
  }

  testWidgets('刷新按钮保留尺寸且同一请求未结束不能重复触发', (tester) async {
    final pending = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RefreshActionButton(
            tooltip: '刷新合成列表',
            onRefresh: () {
              calls++;
              return pending.future;
            },
          ),
        ),
      ),
    );
    final target = find.byType(IconButton);
    final before = tester.getRect(target);
    await tester.tap(target);
    await tester.pump();
    expect(tester.getRect(target), before);
    await tester.tap(target);
    expect(calls, 1);
    pending.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(target).onPressed, isNotNull);
  });

  testWidgets('刷新中的旧写入按钮原位禁用，新结果返回后恢复', (tester) async {
    var writes = 0;
    final pageData = const ReadResult<LibBookBookingsPage>(
      data: LibBookBookingsPage(
        complete: true,
        page: 1,
        limit: 20,
        total: 2,
        bookings: [
          LibBookBooking(
            id: 'b1',
            nameMerge: '合成图书馆预约',
            areaName: '自习区',
            seatNo: 'A1',
            day: '2026-09-04',
            beginTime: '08:00',
            endTime: '10:00',
            status: 1,
            statusName: '有效',
            cancelEligibility: ActionEligibility.allowed,
            cancelTarget: 'synthetic-booking',
          ),
          LibBookBooking(
            id: 'b2',
            nameMerge: '下方内容',
            areaName: '自习区',
            seatNo: 'A2',
            day: '2026-09-04',
            beginTime: '10:00',
            endTime: '12:00',
            status: 6,
            statusName: '已结束',
            cancelEligibility: ActionEligibility.denied,
          ),
        ],
      ),
      pagination: PageInfo(page: 1, size: 20, total: 2),
    );
    final refreshGate = Completer<void>();
    var reads = 0;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is LibbookBookingsKey) {
          if (++reads > 1) await refreshGate.future;
          return pageData;
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final viewKey = GlobalKey<LibbookBookingsViewState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LibbookBookingsView(
            key: viewKey,
            store: store,
            cacheEpoch: 0,
            onCancel: (_) async {
              writes++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final button = find.widgetWithText(OutlinedButton, '取消预约');
    final before = tester.getTopLeft(find.text('下方内容'));
    unawaited(
      store.refreshDynamicSlot<ReadResult<LibBookBookingsPage>>(
        const LibbookBookingsKey(page: 1, limit: 20),
        userInitiated: true,
        forceRefresh: true,
      ),
    );
    await tester.pump();
    expect(tester.getTopLeft(find.text('下方内容')), before);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    await tester.tap(button);
    expect(writes, 0);
    refreshGate.complete();
    await tester.pumpAndSettle();
    await tester.tap(button);
    expect(writes, 1);
  });

  testWidgets('同查询刷新保留列表位置，换查询空快照不冒用旧结果', (tester) async {
    final ready = SlotState(
      data: ReadResult(data: [for (var i = 0; i < 40; i++) '合成记录 $i']),
    );
    Future<void> mount(SlotState<ReadResult<List<String>>> state) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ResourcePageScaffold<List<String>>(
                state: state,
                emptyTitle: '今天没有课程',
                searchHint: '搜索课程',
                isEmpty: (items) => items.isEmpty,
                builder: (_, items, _) => ListView.builder(
                  itemExtent: 60,
                  itemCount: items.length,
                  itemBuilder: (_, index) => Text(items[index]),
                ),
                onRetry: () {},
              ),
            ),
          ),
        );
    // 列表上方的搜索框自带横向滚动，这里只取纵向结果列表。
    final list = find
        .byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        )
        .first;
    await mount(ready);
    await tester.drag(list, const Offset(0, -400));
    await tester.pumpAndSettle();
    final anchor = find.text('合成记录 8');
    final before = tester.getTopLeft(anchor);
    final scroll = tester.state<ScrollableState>(list);
    final offset = scroll.position.pixels;
    await mount(ready.copyWith(activity: SyncActivity.userRefreshing));
    expect(anchor, findsOneWidget);
    expect(tester.getTopLeft(anchor), before);
    expect(scroll.position.pixels, offset);
    await mount(ready);
    expect(tester.getTopLeft(anchor), before);
    await mount(const SlotState(activity: SyncActivity.initialLoading));
    expect(anchor, findsNothing);
    const empty = SlotState(data: ReadResult(data: <String>[]));
    await mount(empty);
    expect(find.text('今天没有课程'), findsOneWidget);
    final emptyPosition = tester.getTopLeft(find.text('今天没有课程'));
    await mount(
      empty.copyWith(
        activity: SyncActivity.userRefreshing,
        updatedAt: DateTime(2026, 10, 20),
      ),
    );
    expect(tester.getTopLeft(find.text('今天没有课程')), emptyPosition);
  });
}
