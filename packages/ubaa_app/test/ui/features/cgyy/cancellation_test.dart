import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show CgyyOrdersKey, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../../support/write_harness.dart';

void _registerCgyyCancellationWriteTest() {
  testWidgets('场馆取消确认后只消费 typed Allowed action 并直接提交', (tester) async {
    var cancelCalls = 0;
    var writeCompletedCalls = 0;
    await _pumpCgyyCancellationShell(
      tester,
      order: const CgyyOrder(
        id: 17,
        venueName: '羽毛球馆订单',
        reservationDateDetail: '2026-10-27 08:00–09:00',
        reservationStartDate: '2000-01-01 00:00:00',
        orderStatus: 2,
        checkStatus: -2,
        cancelEligibility: ActionEligibility.allowed,
        cancelTarget: CgyyCancelOrderTarget(orderId: 17),
      ),
      onCancel: (received) async {
        cancelCalls++;
        expect(received.orderId, 17);
        expect(received.targetOrderId, 17);
        expect(received.hasCanonicalTarget, isTrue);
        return const ActionResult(
          operation: WriteOperation.cgyyCancelOrder,
          success: true,
          message: '场馆订单取消已提交',
        );
      },
      onWriteCompleted: (_) async => writeCompletedCalls++,
    );

    await _openCgyyCancellation(tester);
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    expect(cancelCalls, 0);
    expect(
      find.ancestor(of: find.text('确认取消'), matching: find.byType(AlertDialog)),
      findsOneWidget,
      reason: '取消确认应覆盖在原预约页面上，保留列表上下文',
    );
    expect(find.text('羽毛球馆订单'), findsOneWidget);
    expect(find.text('取消这条研讨室预约？'), findsOneWidget);

    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();
    expect(cancelCalls, 1);
    expect(writeCompletedCalls, 1);
    expect(find.text('场馆订单取消已提交'), findsOneWidget);
  });

  testWidgets('窄屏双倍字体可取消弹窗且不发请求', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    var cancels = 0;
    await _pumpCgyyCancellationShell(
      tester,
      order: _allowedOrder,
      onCancel: (_) async {
        cancels++;
        throw StateError('不应提交');
      },
    );
    await _openCgyyCancellation(tester);
    await tester.ensureVisible(find.text('取消预约'));
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    expect(find.text('取消这条研讨室预约？'), findsOneWidget);
    expect(find.text('确认取消').hitTestable(), findsOneWidget);
    expect(find.text('保留预约').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('保留预约'));
    await tester.pumpAndSettle();
    expect(cancels, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('场馆取消结果未知不自动重试且不触发完成刷新', (tester) async {
    var cancelCalls = 0;
    var writeCompletedCalls = 0;
    await _pumpCgyyCancellationShell(
      tester,
      order: _allowedOrder,
      onCancel: (_) async {
        cancelCalls++;
        return const ActionResult(
          operation: WriteOperation.cgyyCancelOrder,
          success: false,
          message: '结果未确认，请刷新后查看，勿重复提交',
        );
      },
      onWriteCompleted: (_) async => writeCompletedCalls++,
    );

    await _openCgyyCancellation(tester);
    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();

    expect(cancelCalls, 1);
    expect(writeCompletedCalls, 0);
    expect(find.text('结果未确认，请刷新后查看，勿重复提交'), findsOneWidget);
  });

  testWidgets('场馆取消 denied unknown 或目标不一致时不显示取消入口', (tester) async {
    for (final order in const <CgyyOrder>[
      CgyyOrder(
        id: 17,
        venueName: '羽毛球馆订单',
        orderStatus: 2,
        cancelEligibility: ActionEligibility.denied,
        cancelledTarget: CgyyCancelOrderTarget(orderId: 17),
      ),
      CgyyOrder(
        id: 17,
        venueName: '羽毛球馆订单',
        cancelEligibility: ActionEligibility.unknown,
      ),
      CgyyOrder(
        id: 17,
        venueName: '羽毛球馆订单',
        orderStatus: 1,
        checkStatus: 2,
        cancelEligibility: ActionEligibility.allowed,
        cancelTarget: CgyyCancelOrderTarget(orderId: 18),
      ),
    ]) {
      await _pumpCgyyCancellationShell(tester, order: order);
      await _openCgyyCancellation(tester);
      expect(find.text('取消预约'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}

Future<void> _pumpCgyyCancellationShell(
  WidgetTester tester, {
  required CgyyOrder order,
  CgyyCancelExecutor? onCancel,
  Future<void> Function(WriteOperation)? onWriteCompleted,
}) async {
  final client = FakeBridgeSessionClient();
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  final page = ReadResult<CgyyOrdersPage>(
    resolvedRoute: ConnectionMode.direct,
    pagination: const PageInfo(page: 1, size: 20, total: 1, totalPages: 1),
    data: CgyyOrdersPage(
      complete: true,
      content: <CgyyOrder>[order],
      totalElements: 1,
      totalPages: 1,
      size: 20,
      number: 0,
    ),
  );
  client.remoteDynamicData[const CgyyOrdersKey()] = page;
  store
      .dynamicSlot<ReadResult<CgyyOrdersPage>>(const CgyyOrdersKey())
      .seed(page, updatedAt: DateTime.now());
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        store: store,
        snapshots: <FeatureId, FeatureSnapshot>{
          for (final feature in FeatureId.values)
            feature: FeatureSnapshot(
              feature: feature,
              status: FeatureLoadStatus.success,
              summary: '已加载',
            ),
        },
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onCancelCgyy: onCancel,
        onWriteCompleted: onWriteCompleted,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
}

Future<void> _openCgyyCancellation(WidgetTester tester) async {
  await tester.tap(find.byIcon(UiDestination.campus.icon));
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.cgyy);
  await tester.pumpAndSettle();
  await tester.tap(find.text('我的预约'));
  await tester.pumpAndSettle();
}

void main() {
  _registerCgyyCancellationWriteTest();
}

const _allowedOrder = CgyyOrder(
  id: 17,
  venueName: '羽毛球馆订单',
  reservationDateDetail: '2026-10-27 08:00–09:00',
  orderStatus: 1,
  checkStatus: 2,
  cancelEligibility: ActionEligibility.allowed,
  cancelTarget: CgyyCancelOrderTarget(orderId: 17),
);
