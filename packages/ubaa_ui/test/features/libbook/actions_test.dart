import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/navigation.dart';
import '../../support/write_harness.dart';

const _reserveAction = LibbookReserveAction(
  areaId: 'area-result-safe',
  seatId: 'seat-result-safe',
  day: '2026-09-04',
  segment: 'segment-result-safe',
  startTime: '08:00',
  endTime: '10:00',
  eligibility: ActionEligibility.allowed,
);

const _cancelAction = LibbookCancelAction(
  bookingId: 'booking-authority',
  page: 2,
  limit: 10,
  eligibility: ActionEligibility.allowed,
);

void main() {
  testWidgets('图书馆预约 denied unknown 或 action 缺失时默认拒绝', (tester) async {
    var reserveCalls = 0;
    await _pumpLibbookShell(
      tester,
      details: const [
        FeatureDetail(
          title: '缺失 action 的座位',
          fields: [
            FeatureField(label: '分区 ID', value: 'display-area-only'),
            FeatureField(label: '座位 ID', value: 'display-seat-only'),
            FeatureField(label: '日期', value: '2026-09-04'),
            FeatureField(label: '时段', value: '3'),
            FeatureField(label: '开始时间', value: '08:00'),
            FeatureField(label: '结束时间', value: '10:00'),
            FeatureField(label: '可预约', value: '是'),
          ],
        ),
        FeatureDetail(
          title: 'denied 座位',
          fields: [FeatureField(label: '可预约', value: '是')],
          actions: [
            LibbookReserveAction(
              areaId: 'area-denied',
              seatId: 'seat-denied',
              day: '2026-09-04',
              segment: '3',
              startTime: '08:00',
              endTime: '10:00',
              eligibility: ActionEligibility.denied,
            ),
          ],
        ),
        FeatureDetail(
          title: 'unknown 座位',
          fields: [FeatureField(label: '可预约', value: '是')],
          actions: [
            LibbookReserveAction(
              areaId: 'area-unknown',
              seatId: 'seat-unknown',
              day: '2026-09-04',
              segment: '3',
              startTime: '08:00',
              endTime: '10:00',
              eligibility: ActionEligibility.unknown,
            ),
          ],
        ),
      ],
      onReserve: (_) async {
        reserveCalls++;
        throw StateError('不应调用图书馆预约');
      },
    );

    expect(_actionButtonFor('缺失 action 的座位', '预约此座位'), findsNothing);
    for (final title in ['denied 座位', 'unknown 座位']) {
      final button = _actionButtonFor(title, '预约此座位');
      expect(button, findsOneWidget);
      expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    }
    expect(reserveCalls, 0);
  });

  testWidgets('图书馆预约明确业务失败防重入且不刷新', (tester) async {
    var reserveCalls = 0;
    var refreshCalls = 0;
    final submit = Completer<ActionResult>();
    await _pumpLibbookShell(
      tester,
      details: const [
        FeatureDetail(
          title: '图书馆预约结果座位',
          fields: [FeatureField(label: '可预约', value: '否')],
          actions: [_reserveAction],
        ),
      ],
      onReserve: (action) {
        reserveCalls++;
        expect(identical(action, _reserveAction), isTrue);
        return submit.future;
      },
      onRefresh: (_) async => refreshCalls++,
    );

    await tester.tap(find.text('预约此座位'));
    await tester.pump();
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
    await _pumpLibbookShell(
      tester,
      details: const [
        FeatureDetail(
          title: '图书馆预约',
          fields: [
            FeatureField(label: '预约 ID', value: 'display-id-wrong'),
            FeatureField(label: '状态码', value: '8'),
            FeatureField(label: '状态', value: '展示文案声称已结束'),
          ],
          actions: [_cancelAction],
        ),
      ],
      onCancel: (action) {
        cancelCalls++;
        expect(identical(action, _cancelAction), isTrue);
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

  testWidgets('图书馆取消 denied unknown 或 action 缺失时默认拒绝', (tester) async {
    var cancelCalls = 0;
    await _pumpLibbookShell(
      tester,
      details: const [
        FeatureDetail(
          title: '缺失 action 的预约',
          fields: [
            FeatureField(label: '预约 ID', value: 'display-only'),
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
        ),
        FeatureDetail(
          title: 'denied 预约',
          fields: [
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
          actions: [
            LibbookCancelAction(
              bookingId: 'booking-denied',
              page: 1,
              limit: 20,
              eligibility: ActionEligibility.denied,
            ),
          ],
        ),
        FeatureDetail(
          title: 'unknown 预约',
          fields: [
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
          actions: [
            LibbookCancelAction(
              bookingId: 'booking-unknown',
              page: 1,
              limit: 20,
              eligibility: ActionEligibility.unknown,
            ),
          ],
        ),
      ],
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
    await _pumpLibbookShell(
      tester,
      details: const [
        FeatureDetail(title: '可取消预约', actions: [_cancelAction]),
      ],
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
  required List<FeatureDetail> details,
  LibbookReserveExecutor? onReserve,
  LibbookCancelExecutor? onCancel,
  Future<void> Function(WriteOperation)? onRefresh,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        snapshots: {
          for (final feature in FeatureId.values)
            feature: FeatureSnapshot(
              feature: feature,
              status: FeatureLoadStatus.success,
              summary: '已加载',
              details: feature == FeatureId.libbook ? details : const [],
            ),
        },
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
}

Finder _actionButtonFor(String title, String label) {
  final card = find.ancestor(of: find.text(title), matching: find.byType(Card));
  return find.descendant(
    of: card,
    matching: find.widgetWithText(OutlinedButton, label),
  );
}
