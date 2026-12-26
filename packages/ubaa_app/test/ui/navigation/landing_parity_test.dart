import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

void main() {
  testWidgets('默认子页保留首次错误，不因打开菜单项而自动重试', (tester) async {
    final state = await _open(tester, FeatureId.libbook, failInitial: true);
    await tester.pumpAndSettle();
    expect(state.queries, isEmpty);
    expect(state.libraryLoads, 1);
    expect(find.text('网络不可用'), findsOneWidget);
  });
  testWidgets('默认子页复用对应预载快照而显式刷新仍发起读取', (tester) async {
    final state = await _open(tester, FeatureId.bykc);
    expect(state.queries, isEmpty);
    expect(find.text('合成预载结果'), findsOneWidget);
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);

    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(1));
  });
  for (final feature in [FeatureId.bykc, FeatureId.libbook, FeatureId.cgyy]) {
    testWidgets('${feature.title}进入第一页，分段替换页面，返回退出功能', (tester) async {
      final state = await _open(tester, feature);
      expect(find.text('合成预载结果'), findsOneWidget);
      await tester.tap(find.text(feature == FeatureId.bykc ? '已选' : '我的预约'));
      await tester.pumpAndSettle();
      expect(state.queries.single, switch (feature) {
        FeatureId.bykc => CoreSlotId.bykcChosen,
        FeatureId.libbook => const LibbookBookingsKey(page: 1, limit: 20),
        _ => const CgyyOrdersKey(),
      });
      expect(find.text('合成子结果'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Card, feature.title), findsOneWidget);
      expect(find.text('合成子结果'), findsNothing);
    });
  }
  testWidgets('研讨室分段旁的查看密码打开门锁页', (tester) async {
    final state = await _open(tester, FeatureId.cgyy);
    expect(
      find.byKey(ValueKey(('feature-landing', FeatureId.cgyy))),
      findsNothing,
    );
    expect(find.widgetWithText(AppBar, FeatureId.cgyy.title), findsOneWidget);
    await tester.tap(find.byTooltip('查看密码'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '查看密码'), findsOneWidget);
    expect(find.byType(UbaaCgyyLockDisplayView), findsOneWidget);
    // 门锁密码不走业务列表读取。
    expect(state.queries, isEmpty);
  });
  testWidgets('后台恢复保留当前预约记录，手动刷新期间仍可返回退出', (tester) async {
    final state = await _open(tester, FeatureId.cgyy);
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    state.pending = Completer<void>();
    state.invalidate();
    await tester.pump();
    expect(find.text('合成子结果'), findsOneWidget);
    expect(state.queries, hasLength(1));
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pump();
    expect(state.queries, hasLength(2));
    expect(state.queries.last, const CgyyOrdersKey());
    expect((state.queries.last as CgyyOrdersKey).page, 0);
    expect(find.text('合成子结果'), findsNothing);
    expect(find.text('暂无研讨室预约记录'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    expect(find.widgetWithText(Card, FeatureId.cgyy.title), findsOneWidget);
    state.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, FeatureId.cgyy.title), findsOneWidget);
    expect(find.text('合成子结果'), findsNothing);
  });
  testWidgets('后台预约记录失效不自动读取，重新进入后分段读取恢复', (tester) async {
    final state = await _open(tester, FeatureId.cgyy);
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    state.invalidate();
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(1));
    await tester.tap(find.widgetWithText(Card, FeatureId.cgyy.title));
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(2));
    expect(state.queries.last, const CgyyOrdersKey());
    expect(find.text('合成子结果'), findsOneWidget);
  });
  testWidgets('失效重读失败显示真实错误且只在手动重试后再次读取', (tester) async {
    final state = await _open(tester, FeatureId.cgyy);
    await tester.tap(find.text('我的预约'));
    await tester.pumpAndSettle();
    state.failRead = true;
    state.invalidate();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(2));
    expect(find.text('合成读取失败'), findsOneWidget);
    expect(find.text('暂无研讨室预约记录'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(state.queries, hasLength(2));
    state.failRead = false;
    await tester.tap(find.widgetWithText(FilledButton, '重试'));
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(3));
    expect((state.queries.last as CgyyOrdersKey).page, 0);
    expect(find.text('合成子结果'), findsOneWidget);
  });
  testWidgets('同账号恢复保留预载内容，显式刷新取得新内容', (tester) async {
    final state = await _open(tester, FeatureId.bykc);
    state.invalidate();
    await tester.pumpAndSettle();
    expect(state.queries, isEmpty);
    expect(find.text('合成预载结果'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    expect(state.queries, hasLength(1));
    expect(find.text('合成子结果'), findsOneWidget);
    expect(find.text('合成预载结果'), findsNothing);
  });
  testWidgets('子菜单请求中返回后迟到结果不能替换菜单', (tester) async {
    final state = await _open(tester, FeatureId.libbook);
    state.pending = Completer<void>();
    await tester.tap(find.text('我的预约'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    state.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, FeatureId.libbook.title), findsOneWidget);
    expect(find.text('合成子结果'), findsNothing);
    expect(state.queries.single, const LibbookBookingsKey(page: 1, limit: 20));
  });
}

Future<_HarnessState> _open(
  WidgetTester tester,
  FeatureId feature, {
  bool failInitial = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final key = GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: _Harness(key: key, feature: feature, failInitial: failInitial),
    ),
  );
  await tester.pumpAndSettle();
  final card = find.widgetWithText(Card, feature.title);
  if (card.evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      card,
      200,
      scrollable: find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(Scrollable),
      ),
    );
  }
  await tester.ensureVisible(card);
  await tester.tap(card);
  await tester.pumpAndSettle();
  return key.currentState!;
}

class _Harness extends StatefulWidget {
  const _Harness({required this.feature, required this.failInitial, super.key});
  final bool failInitial;
  final FeatureId feature;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final queries = <Object>[];
  Completer<void>? pending;
  int epoch = 0, libraryLoads = 0;
  bool failRead = false;
  final client = FakeBridgeSessionClient();
  late final store = ResourceStore(client: client);

  void invalidate() {
    store
        .dynamicSlot<ReadResult<CgyyOrdersPage>>(const CgyyOrdersKey())
        .markStale();
    setState(() => epoch++);
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    store
        .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(catalogKey)
        .seed(fixtureCatalog('合成预载结果'), updatedAt: now);
    store
        .dynamicSlot<ReadResult<List<CgyyVenueSite>>>(const CgyySitesKey())
        .seed(
          const ReadResult(
            data: [
              CgyyVenueSite(
                id: 1,
                siteName: '合成预载结果',
                venueName: '合成预载结果',
                campusName: '沙河校区',
              ),
            ],
          ),
          updatedAt: now,
        );
    final day = homeDateKey(homeCampusTime(now));
    final dayKey = CgyyDayKey(siteId: 1, date: day);
    store
        .dynamicSlot<ReadResult<CgyyDayInfo>>(dayKey)
        .seed(
          client.defaultDynamicValue(dayKey)! as ReadResult<CgyyDayInfo>,
          updatedAt: now,
        );
    if (!widget.failInitial) {
      store
          .dynamicSlot<ReadResult<List<LibBookArea>>>(
            LibbookAreasKey(premisesId: 'lib', day: day),
          )
          .seed(const ReadResult(data: []), updatedAt: now);
      store
          .dynamicSlot<ReadResult<List<LibBookLibrary>>>(
            LibbookLibrariesKey(day),
          )
          .seed(
            const ReadResult(
              data: [
                LibBookLibrary(
                  id: 'lib',
                  name: '合成预载结果',
                  freeNum: 0,
                  totalNum: 0,
                  storeys: [],
                ),
              ],
            ),
            updatedAt: now,
          );
    }
    client.onFetchCoreSlot = (id, _, _) async {
      queries.add(id);
      return const ReadResult<List<BykcChosenCourse>>(
        data: [
          BykcChosenCourse(
            id: 1,
            courseId: 42,
            courseName: '合成子结果',
            signEligibility: ActionEligibility.denied,
            signOutEligibility: ActionEligibility.denied,
            deselectEligibility: ActionEligibility.denied,
          ),
        ],
      );
    };
    client.onFetchDynamicSlot = (key, _, _) async {
      if (key is LibbookLibrariesKey) {
        libraryLoads++;
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '网络不可用',
          message: '请稍后重试',
          retryable: true,
        );
      }
      queries.add(key);
      await pending?.future;
      if (failRead) {
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '合成读取失败',
          message: '请重试',
          retryable: true,
        );
      }
      return switch (key) {
        BykcCoursesKey() => fixtureCatalog('合成子结果'),
        CgyyOrdersKey() => fixtureOrders('合成子结果'),
        LibbookBookingsKey() => const ReadResult<LibBookBookingsPage>(
          data: LibBookBookingsPage(
            complete: true,
            bookings: [
              LibBookBooking(
                id: '1',
                nameMerge: '合成子结果',
                areaName: '自习区',
                seatNo: 'A1',
                day: '2026-09-04',
                beginTime: '08:00',
                endTime: '09:00',
                statusName: '已结束',
                cancelEligibility: ActionEligibility.denied,
              ),
            ],
            page: 1,
            limit: 20,
            total: 1,
          ),
        ),
        _ => throw StateError('意外查询'),
      };
    };
  }

  @override
  void dispose() {
    store.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ShellFixture(
    store: store,
    readCacheEpoch: epoch,
    initialDestination: UiDestination.forFeature(widget.feature),
  ).build();
}
