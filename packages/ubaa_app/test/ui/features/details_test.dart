import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/home_shell_harness.dart' show resolvedHomeSnapshots;
import '../support/typed_resources.dart';
import '../support/ui/cgyy_writes.dart' show fixtureFillCgyyForm;
import '../support/ui/ygdk_writes.dart'
    show fixtureValidYgdkPhoto, fixtureYgdkStore;
import '../support/write_harness.dart';

void _registerFeatureRenderingTests() {
  testWidgets('功能卡片打开真实详情字段而不是占位页', (tester) async {
    var clearedAccount = false;
    final store = fixtureStore();
    seedSchedule(store, fixtureWeek('高等数学'));
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async => clearedAccount = true,
        ),
      ),
    );
    await openFeature(tester, FeatureId.schedule);
    await tester.pumpAndSettle();
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.text('主楼 101'), findsOneWidget);
    expect(find.textContaining('只读详情页面将在'), findsNothing);

    await tester.ensureVisible(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回'), findsNothing);
    await openUtility(tester, '设置');
    await tester.pumpAndSettle();
    expect(find.text('直连'), findsNothing);
    expect(find.text('连接模式'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('退出并清除本机数据'),
      200,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出并清除本机数据'));
    await tester.pumpAndSettle();
    expect(find.text('退出并清除数据？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(clearedAccount, isFalse);
    await tester.ensureVisible(find.text('退出并清除本机数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出并清除本机数据'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出并清除'));
    await tester.pumpAndSettle();
    expect(clearedAccount, isTrue);
  });
}

void _registerFeatureInputTests() {
  testWidgets('场馆可预约时段先填写 typed 信息后直接提交', (tester) async {
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
        CgyySitesKey() => const ReadResult<List<CgyyVenueSite>>(
          data: [
            CgyyVenueSite(
              id: 3,
              siteName: '展示站点300',
              venueName: '合成研讨楼',
              campusName: '沙河校区',
            ),
          ],
          resolvedRoute: ConnectionMode.direct,
        ),
        CgyyDayKey() => ReadResult<CgyyDayInfo>(
          resolvedRoute: ConnectionMode.direct,
          data: CgyyDayInfo(
            venueSiteId: 3,
            reservationDate: '2026-09-03',
            availableDates: const ['2026-09-03'],
            timeSlots: const [
              CgyyTimeSlot(
                id: 5,
                beginTime: '08:00',
                endTime: '09:00',
                label: '展示时段500',
              ),
              CgyyTimeSlot(
                id: 6,
                beginTime: '09:00',
                endTime: '10:00',
                label: '展示时段600',
              ),
            ],
            spaces: [
              for (final space in [4, 5])
                CgyySpaceAvailability(
                  spaceId: space,
                  venueSpaceGroupId: 9,
                  spaceName: space == 4 ? '讨论室400' : '另一空间',
                  venueSiteId: 3,
                  slots: [
                    for (final id in [5, 6])
                      CgyySlotStatus(
                        timeId: id,
                        reservationStatus: 1,
                        reservationEligibility: ActionEligibility.allowed,
                        reservationTarget: CgyyReservationTarget(
                          venueSiteId: 3,
                          reservationDate: '2026-09-03',
                          spaceId: space,
                          timeId: id,
                          venueSpaceGroupId: 9,
                          timeOrdinal: id - 5,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        _ => null,
      };
    final store = fixtureStore(client);
    var submitCalls = 0;
    var completedCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitCgyy: (input) async {
            submitCalls++;
            expect(input.actions.first.venueSiteId, 3);
            expect(input.actions.first.reservationDate, '2026-09-03');
            expect(input.actions.map((action) => action.spaceId), <int>[4, 4]);
            expect(input.actions.map((action) => action.timeId), <int>[5, 6]);
            expect(input.phone, 'phone-placeholder');
            expect(input.purposeType, 2);
            return const ActionResult(
              operation: WriteOperation.cgyySubmitReservation,
              success: true,
              message: '研讨室预约结果已提交，请刷新订单确认',
              cgyyReceipt: CgyyReservationReceipt(
                orderId: 42,
                venueSiteId: 3,
                reservationDate: '2026-09-03',
                orderStatus: 1,
              ),
            );
          },
          onWriteCompleted: (_) async => completedCalls++,
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);
    await tester.pumpAndSettle();
    for (final time in ['08:00–09:00', '09:00–10:00']) {
      final slot = find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            (w.properties.label?.startsWith('讨论室400 ') ?? false) &&
            (w.properties.label?.contains(' $time ') ?? false),
      );
      await tester.tap(slot);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('cgyy-selection-summary')),
        findsOneWidget,
      );
    }
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilterChip, '另一空间'), findsNothing);
    expect(find.text('填写预约信息'), findsOneWidget);
    await fixtureFillCgyyForm(tester, joiners: '合成参与人');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(submitCalls, 1);
    expect(completedCalls, 1);
    expect(find.text('研讨室预约结果已提交，请刷新订单确认'), findsOneWidget);
  });

  testWidgets('阳光打卡填写时间并选择内存照片后直接提交', (tester) async {
    final store = fixtureYgdkStore();
    var prepareCalls = 0;
    var commitCalls = 0;
    var ygdkRefreshCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitYgdk: (input) async {
            prepareCalls++;
            expect(input.action.classifyId, 31);
            expect(input.action.itemId, 7);
            expect(input.action.eligibility, ActionEligibility.allowed);
            expect(input.startTime, '2026-09-01 08:00');
            expect(input.endTime, '2026-09-01 09:00');
            expect(input.photo.fileName, 'photo-placeholder.png');
            commitCalls++;
            return const ActionResult(
              operation: WriteOperation.ygdkSubmit,
              success: true,
              message: '阳光打卡结果已提交，请刷新记录确认',
              ygdkReceipt: YgdkSubmitReceipt(recordId: 41),
            );
          },
          onPickYgdkPhoto: () async => YgdkPhotoInput(
            bytes: base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJ'
              'AAAADUlEQVQIHWP4z8DwHwAFgAI/ScLZYQAAAABJRU5ErkJggg==',
            ),
            fileName: 'photo-placeholder.png',
            mimeType: 'image/png',
          ),
          onWriteCompleted: (_) async => ygdkRefreshCalls++,
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.ygdk);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新增打卡'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, '开始时间'),
      '2026-09-01 08:00',
    );
    await tester.enterText(
      find.widgetWithText(TextField, '结束时间'),
      '2026-09-01 09:00',
    );
    await tester.ensureVisible(find.text('选择照片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('选择照片'));
    await tester.pumpAndSettle();
    expect(find.text('已选择照片：photo-placeholder.png'), findsOneWidget);
    expect(find.byWidgetPredicate(_isPhotoImage), findsOneWidget);
    await tester.tap(find.text('提交打卡'));
    await tester.pumpAndSettle();
    expect(find.byWidgetPredicate(_isPhotoImage), findsNothing);
    expect(prepareCalls, 1);
    expect(commitCalls, 1);
    expect(ygdkRefreshCalls, 1);
    expect(find.text('阳光打卡结果已提交，请刷新记录确认'), findsOneWidget);
  });

  testWidgets('阳光打卡不从展示标签推测目标且 unknown 资格 fail-closed', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    final now = DateTime.now();
    store.ygdk.seed(
      const ReadResult<YgdkOverview>(
        resolvedRoute: ConnectionMode.direct,
        data: YgdkOverview(
          complete: true,
          retainedCounts: false,
          summary: YgdkTermSummary(termCount: 0, termCountUnobserved: false),
          classifyId: 31,
          classifyName: '体育',
          defaultItemId: 7,
          defaultItemName: '未知资格',
          items: <YgdkItem>[
            YgdkItem(
              itemId: 7,
              name: '未知资格',
              submitEligibility: ActionEligibility.unknown,
              submitTarget: YgdkSubmitTarget(classifyId: 31, itemId: 7),
            ),
          ],
        ),
      ),
      updatedAt: now,
    );
    store
        .dynamicSlot<ReadResult<YgdkRecordsPage>>(const YgdkRecordsKey())
        .seed(
          const ReadResult<YgdkRecordsPage>(
            resolvedRoute: ConnectionMode.direct,
            data: YgdkRecordsPage(
              content: <YgdkRecord>[],
              total: 0,
              page: 1,
              size: 20,
              hasMore: false,
            ),
            pagination: PageInfo(page: 1, size: 20, total: 0, hasMore: false),
          ),
          updatedAt: now,
        );
    var prepareCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onSubmitYgdk: (_) async {
            prepareCalls++;
            throw StateError('不应提交');
          },
          onPickYgdkPhoto: fixtureValidYgdkPhoto,
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );

    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.ygdk);
    await tester.pumpAndSettle();

    final fab = tester.widget<FloatingActionButton>(
      find.byWidgetPredicate(
        (w) => w is FloatingActionButton && w.tooltip == '新增打卡',
      ),
    );
    expect(fab.onPressed, isNull);
    expect(prepareCalls, 0);
  });

  testWidgets('图书馆预约只透传 typed action 而不解析误导展示字段', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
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
              id: 'area-authority',
              name: 'display-area-wrong',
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
            id: 'area-authority',
            name: 'display-area-wrong',
            days: [
              LibBookDaySchedule(
                day: '2026-09-02',
                bookStart: '00:00',
                bookEnd: '23:59',
                bookClose: '23:59',
                timeSlots: [
                  LibBookTimeSlot(
                    id: 'segment-authority',
                    start: '10:00',
                    end: '12:00',
                    label: 'display-segment-wrong',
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
              id: 'display-seat-wrong',
              name: '错误展示编号',
              no: 'A-01',
              status: 1,
              statusName: '空闲',
              reserveEligibility: ActionEligibility.allowed,
              reserveTarget: 'seat-authority',
            ),
          ],
          resolvedRoute: ConnectionMode.direct,
        ),
        _ => null,
      };
    final store = fixtureStore(client);
    var prepareCalls = 0;
    var commitCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onReserveLibbook: (action) async {
            prepareCalls++;
            expect(action.seatId, isNot('display-seat-wrong'));
            expect(action.areaId, 'area-authority');
            expect(action.seatId, 'seat-authority');
            expect(action.day, '2026-09-02');
            expect(action.segment, 'segment-authority');
            expect(action.startTime, '10:00');
            expect(action.endTime, '12:00');
            expect(action.eligibility, ActionEligibility.allowed);
            commitCalls++;
            return const ActionResult(
              operation: WriteOperation.libbookReserve,
              success: true,
              message: '预约结果已提交，请刷新预约记录确认',
            );
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.libbook);
    await tester.pumpAndSettle();
    await tester.tap(find.text('A-01'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('预约此座位'));
    await tester.pumpAndSettle();
    expect(prepareCalls, 1);
    expect(commitCalls, 1);
    expect(find.text('预约结果已提交，请刷新预约记录确认'), findsOneWidget);
  });
}

void _registerFeatureCollectionTests() {
  testWidgets('长详情列表连续滚动且筛选回到顶部', (tester) async {
    final store = fixtureStore();
    store.grades.seed(
      fixtureGrades([for (var i = 1; i <= 21; i++) '课程 $i']),
      updatedAt: DateTime.now(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.grades);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('课程 21'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView).last,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('课程 21'), findsOneWidget);
    await tester.enterText(searchField, '课程 1');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ListView).last,
        matching: find.text('课程 1'),
      ),
      findsOneWidget,
    );
    expect(searchText(tester), '课程 1');
  });

  testWidgets('超长详情列表惰性构建并可连续滚动', (tester) async {
    final store = fixtureStore();
    store.grades.seed(
      fixtureGrades([for (var i = 1; i <= 1000; i++) '长列表课程 $i']),
      updatedAt: DateTime.now(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.grades);
    await tester.pumpAndSettle();
    final scroll = find
        .descendant(
          of: find.byType(ListView).last,
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('长列表课程 121'),
      800,
      scrollable: scroll,
      maxScrolls: 40,
    );
    expect(find.text('长列表课程 121'), findsOneWidget);
    expect(find.text('长列表课程 1'), findsNothing, reason: '离屏行应释放渲染节点');
    expect(tester.takeException(), isNull);
  });

  testWidgets('服务端分页不足一屏时按 Core 元数据自动续载', (tester) async {
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        final page = (key as BykcCoursesKey).page;
        return fixtureCatalog('第$page页课程', page: page, total: 2);
      };
    final store = fixtureStore(client);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: resolvedHomeSnapshots(),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await openQueryPanel(tester);
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    await tester.pumpAndSettle();
    expect(
      client.fetchedDynamicSlots.whereType<BykcCoursesKey>().map(
        (key) => key.page,
      ),
      [1, 2],
    );
    expect(find.text('第2页课程'), findsOneWidget);
  });

  testWidgets('查询失败重试会复用当前 typed 查询而不是退回摘要', (tester) async {
    final client = FakeBridgeSessionClient();
    final store = fixtureStore(client);
    var retryCalls = 0;
    client.onFetchCoreSlot = (id, _, _) async {
      expect(id, CoreSlotId.exams);
      if (client.fetchedCoreSlots.length == 1) {
        throw const BackendException(
          UbaaErrorCode.networkError,
          retryable: true,
        );
      }
      return fixtureExams;
    };
    store.exams.seed(fixtureExams, updatedAt: DateTime.now());
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: resolvedHomeSnapshots(),
          onRefresh: () async {},
          onRetryFeature: (_) async => retryCalls++,
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.exam);
    await openQueryPanel(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '已安排'));
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('待安排课程'), findsNothing);
    await store.refreshCoreSlot(
      CoreSlotId.exams,
      userInitiated: true,
      forceRefresh: true,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(retryCalls, 0);
    expect(client.fetchedCoreSlots, [CoreSlotId.exams, CoreSlotId.exams]);
    expect(find.text('保留课程 1'), findsOneWidget);
    expect(find.text('待安排课程'), findsNothing);
  });
}

void main() {
  _registerFeatureRenderingTests();
  _registerFeatureInputTests();
  _registerFeatureCollectionTests();
}

/// 用户照片预览；应用图标等资源图即使按显示尺寸解码（ResizeImage）也不算。
bool _isPhotoImage(Widget w) {
  if (w is! Image) return false;
  final image = w.image;
  final source = image is ResizeImage ? image.imageProvider : image;
  return source is! AssetImage;
}
