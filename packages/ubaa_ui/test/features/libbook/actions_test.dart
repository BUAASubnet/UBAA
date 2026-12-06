import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/navigation.dart';
import '../../support/write_harness.dart';

const _libbookResultAction = LibbookReserveAction(
  areaId: 'area-result-safe',
  seatId: 'seat-result-safe',
  day: '2026-09-04',
  segment: 'segment-result-safe',
  startTime: '08:00',
  endTime: '10:00',
  eligibility: ActionEligibility.allowed,
);

void _registerLibbookWriteResultTests() {
  testWidgets('图书馆预约 denied unknown 或 action 缺失时默认拒绝', (tester) async {
    var reserveCalls = 0;
    final snapshots = _libbookSnapshots(<FeatureDetail>[
      const FeatureDetail(
        title: '缺失 action 的座位',
        fields: <FeatureField>[
          FeatureField(label: '分区 ID', value: 'display-area-only'),
          FeatureField(label: '座位 ID', value: 'display-seat-only'),
          FeatureField(label: '日期', value: '2026-09-04'),
          FeatureField(label: '时段', value: '3'),
          FeatureField(label: '开始时间', value: '08:00'),
          FeatureField(label: '结束时间', value: '10:00'),
          FeatureField(label: '可预约', value: '是'),
        ],
      ),
      const FeatureDetail(
        title: 'denied 座位',
        fields: <FeatureField>[FeatureField(label: '可预约', value: '是')],
        actions: <FeatureAction>[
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
      const FeatureDetail(
        title: 'unknown 座位',
        fields: <FeatureField>[FeatureField(label: '可预约', value: '是')],
        actions: <FeatureAction>[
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
    ]);

    await _pumpLibbookShell(
      tester,
      snapshots: snapshots,
      onReserve: (_) async {
        reserveCalls++;
        throw StateError('不应调用图书馆预约');
      },
    );

    final missingButton = _libbookButtonFor('缺失 action 的座位');
    final deniedButton = _libbookButtonFor('denied 座位');
    final unknownButton = _libbookButtonFor('unknown 座位');
    expect(missingButton, findsNothing);
    expect(deniedButton, findsOneWidget);
    expect(unknownButton, findsOneWidget);
    expect(tester.widget<OutlinedButton>(deniedButton).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(unknownButton).onPressed, isNull);
    expect(reserveCalls, 0);
  });

  testWidgets('图书馆预约明确业务失败防重入且不刷新', (tester) async {
    var reserveCalls = 0;
    var refreshCalls = 0;
    final submit = Completer<ActionResult>();
    await _pumpLibbookResult(
      tester,
      onReserve: (action) {
        reserveCalls++;
        expect(identical(action, _libbookResultAction), isTrue);
        return submit.future;
      },
      onRefresh: () => refreshCalls++,
    );

    expect(reserveCalls, 1);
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

  testWidgets('图书馆预约结果未知提示刷新查看且不自动重试或泄露消息', (tester) async {
    var reserveCalls = 0;
    var refreshCalls = 0;
    await _pumpLibbookResult(
      tester,
      onReserve: (_) async {
        reserveCalls++;
        return const ActionResult(
          operation: WriteOperation.libbookReserve,
          success: false,
          message: '结果未确认，请刷新后查看，勿重复提交',
        );
      },
      onRefresh: () => refreshCalls++,
    );

    await tester.pumpAndSettle();

    expect(reserveCalls, 1);
    expect(refreshCalls, 0);
    expect(find.text('结果未确认，请刷新后查看，勿重复提交'), findsOneWidget);
  });
}

const _libbookCancelAction = LibbookCancelAction(
  bookingId: 'booking-authority',
  page: 2,
  limit: 10,
  eligibility: ActionEligibility.allowed,
);

void _registerLibbookCancellationWriteTest() {
  testWidgets('图书馆取消只消费 typed action 且经前端确认防重入提交一次', (tester) async {
    var cancelCalls = 0;
    var refreshCalls = 0;
    final submit = Completer<ActionResult>();
    await _pumpLibbookCancelShell(
      tester,
      details: const <FeatureDetail>[
        FeatureDetail(
          title: '图书馆预约',
          fields: <FeatureField>[
            FeatureField(label: '预约 ID', value: 'display-id-wrong'),
            FeatureField(label: '状态码', value: '8'),
            FeatureField(label: '状态', value: '展示文案声称已结束'),
          ],
          actions: <FeatureAction>[_libbookCancelAction],
        ),
      ],
      onCancel: (action) {
        cancelCalls++;
        expect(identical(action, _libbookCancelAction), isTrue);
        return submit.future;
      },
      onRefresh: (operation, query) async {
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
    await _pumpLibbookCancelShell(
      tester,
      details: const <FeatureDetail>[
        FeatureDetail(
          title: '缺失 action 的预约',
          fields: <FeatureField>[
            FeatureField(label: '预约 ID', value: 'display-only'),
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
        ),
        FeatureDetail(
          title: 'denied 预约',
          fields: <FeatureField>[
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
          actions: <FeatureAction>[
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
          fields: <FeatureField>[
            FeatureField(label: '状态码', value: '1'),
            FeatureField(label: '状态', value: '有效'),
          ],
          actions: <FeatureAction>[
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

    expect(_libbookCancelButtonFor('缺失 action 的预约'), findsNothing);
    expect(_libbookCancelButtonFor('denied 预约'), findsNothing);
    final unknown = _libbookCancelButtonFor('unknown 预约');
    expect(unknown, findsOneWidget);
    expect(tester.widget<OutlinedButton>(unknown).onPressed, isNull);
    expect(cancelCalls, 0);
  });

  testWidgets('图书馆取消确定业务 false 不刷新也不显示成功', (tester) async {
    var refreshCalls = 0;
    await _pumpLibbookCancelShell(
      tester,
      details: const <FeatureDetail>[
        FeatureDetail(
          title: '可取消预约',
          actions: <FeatureAction>[_libbookCancelAction],
        ),
      ],
      onCancel: (_) async => const ActionResult(
        operation: WriteOperation.libbookCancelBooking,
        success: false,
        message: '预约取消未完成',
      ),
      onRefresh: (_, __) async => refreshCalls++,
    );

    await tester.tap(find.text('取消预约'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认取消'));
    await tester.pumpAndSettle();
    expect(refreshCalls, 0);
    expect(find.text('预约取消未完成'), findsOneWidget);
  });
}

Future<void> _pumpLibbookCancelShell(
  WidgetTester tester, {
  required List<FeatureDetail> details,
  required LibbookCancelExecutor onCancel,
  Future<void> Function(WriteOperation, FeatureQuery?)? onRefresh,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        snapshots: _libbookSnapshots(details),
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onCancelLibbook: onCancel,
        onWriteCompleted: onRefresh,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await tester.tap(find.byIcon(UiDestination.campus.icon));
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.libbook);
  await tester.pumpAndSettle();
}

Future<void> _pumpLibbookResult(
  WidgetTester tester, {
  required LibbookReserveExecutor onReserve,
  required void Function() onRefresh,
}) async {
  await _pumpLibbookShell(
    tester,
    snapshots: _libbookSnapshots(const <FeatureDetail>[
      FeatureDetail(
        title: '图书馆预约结果座位',
        fields: <FeatureField>[
          FeatureField(label: '分区 ID', value: 'display-area-wrong'),
          FeatureField(label: '座位 ID', value: 'display-seat-wrong'),
          FeatureField(label: '日期', value: '1900-01-01'),
          FeatureField(label: '时段', value: 'display-segment-wrong'),
          FeatureField(label: '可预约', value: '否'),
        ],
        actions: <FeatureAction>[_libbookResultAction],
      ),
    ]),
    onReserve: onReserve,
    onRefresh: (_, __) async => onRefresh(),
  );
  await tester.tap(find.text('预约此座位'));
  await tester.pump();
}

Future<void> _pumpLibbookShell(
  WidgetTester tester, {
  required Map<FeatureId, FeatureSnapshot> snapshots,
  required LibbookReserveExecutor onReserve,
  Future<void> Function(WriteOperation, FeatureQuery?)? onRefresh,
}) async {
  await tester.binding.setSurfaceSize(const Size(800, 1200));
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        snapshots: snapshots,
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onReserveLibbook: onReserve,
        onWriteCompleted: onRefresh,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await tester.tap(find.byIcon(UiDestination.campus.icon));
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.libbook);
  await tester.pumpAndSettle();
}

Map<FeatureId, FeatureSnapshot> _libbookSnapshots(
  List<FeatureDetail> details,
) => <FeatureId, FeatureSnapshot>{
  for (final feature in FeatureId.values)
    feature: FeatureSnapshot(
      feature: feature,
      status: FeatureLoadStatus.success,
      summary: '已加载',
      details: feature == FeatureId.libbook ? details : const <FeatureDetail>[],
    ),
};

Finder _libbookButtonFor(String title) {
  final card = find.ancestor(of: find.text(title), matching: find.byType(Card));
  return find.descendant(
    of: card,
    matching: find.widgetWithText(OutlinedButton, '预约此座位'),
  );
}

Finder _libbookCancelButtonFor(String title) {
  final card = find.ancestor(of: find.text(title), matching: find.byType(Card));
  return find.descendant(
    of: card,
    matching: find.widgetWithText(OutlinedButton, '取消预约'),
  );
}

void main() {
  _registerLibbookWriteResultTests();
  _registerLibbookCancellationWriteTest();
}
