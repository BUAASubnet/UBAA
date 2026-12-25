import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('整页无可用时段提示并允许恢复全部表格', (tester) async {
    await _open(tester, [_dayDetails.first, _dayDetails.last], []);
    expect(find.text('这一天该楼层没有可预约时段'), findsOneWidget);
    await tester.tap(find.text('显示全部时段'));
    await tester.pumpAndSettle();
    expect(_slot('合成研讨室', '09:00–10:00'), findsOneWidget);
    expect(_slot('无时段房间', '09:00–10:00'), findsOneWidget);
  });
  testWidgets('宽屏时段铺满内容宽度，选中汇总随取消更新', (tester) async {
    await _open(tester, _dayDetails, [], width: 1400);
    await tester.tap(find.text('只看可预约'));
    await tester.pumpAndSettle();
    await tester.tap(_slot('合成研讨室', '08:00–09:00'));
    await tester.pumpAndSettle();
    final summary = find.byKey(const ValueKey('cgyy-selection-summary'));
    expect(
      find.descendant(of: summary, matching: find.textContaining('合成研讨室')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: summary, matching: find.textContaining('2026-09-04')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: summary,
        matching: find.textContaining('08:00–09:00'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('清空选择'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);
  });

  testWidgets('窄屏大字时段表头同步滚动且汇总不遮挡下一步', (tester) async {
    await _open(tester, _dayDetails, [], scale: 2);
    await tester.tap(find.text('只看可预约'));
    await tester.pumpAndSettle();
    final head = find.byKey(const ValueKey('cgyy-time-header-scroll'));
    final body = find.byKey(const ValueKey('cgyy-time-body-scroll'));
    await tester.drag(body, const Offset(-220, 0));
    await tester.pumpAndSettle();
    final a = tester.widget<SingleChildScrollView>(head).controller!;
    final b = tester.widget<SingleChildScrollView>(body).controller!;
    expect(a.offset, greaterThan(0));
    expect(a.offset, closeTo(b.offset, .01));
    a.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(_slot('合成研讨室', '08:00–09:00'));
    await tester.pumpAndSettle();
    expect(find.text('下一步').hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('cgyy-selection-summary')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('活动类型首次读取失败可重试且保留已填草稿', (tester) async {
    var calls = 0;
    await _open(
      tester,
      _dayDetails,
      [],
      loadPurposes: (_) async => ++calls == 1
          ? const FeatureResult.failure(
              UiError(
                code: UbaaErrorCode.networkError,
                title: '活动类型读取失败',
                message: '合成错误',
                retryable: true,
              ),
            )
          : _purposes,
    );
    await _form(tester);
    final phone = find.widgetWithText(TextField, '联系电话');
    await tester.enterText(phone, 'synthetic-phone');
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('合成研讨甲'), findsOneWidget);
    expect(tester.widget<TextField>(phone).controller!.text, 'synthetic-phone');
    expect(calls, 2);
  });
  testWidgets('已保存研讨室时段无错误码也可阅读且没有预约下一步', (tester) async {
    await _open(tester, _dayDetails, [], cached: true);
    await tester.tap(find.text('显示全部时段'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('合成研讨室'), findsWidgets);
    expect(find.text('下一步'), findsNothing);
  });

  testWidgets('研讨室用途按原key选择且返回保留选择', (tester) async {
    var calls = 0;
    CgyySubmitInput? input;
    await _open(
      tester,
      _dayDetails,
      [],
      loadPurposes: (_) async {
        calls++;
        return _purposes;
      },
      submit: (value) async {
        input = value;
        throw StateError('仅捕获提交参数');
      },
    );
    await _form(tester);

    expect(find.byType(AlertDialog), findsNothing);
    expect(find.widgetWithText(AppBar, '填写预约信息'), findsOneWidget);
    expect(find.text('已选时段'), findsOneWidget);
    await tester.ensureVisible(find.text('合成研讨甲'));
    await tester.tap(find.text('合成研讨甲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成研讨乙'));
    await tester.pumpAndSettle();
    for (final entry in {
      '联系电话': 'synthetic-phone',
      '预约主题': '合成主题',
      '活动内容': '合成讨论',
      '参与人说明': '合成人员',
    }.entries) {
      final field = find.widgetWithText(TextField, entry.key);
      await tester.ensureVisible(field);
      await tester.enterText(field, entry.value);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('返回修改时段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('合成研讨乙'), findsOneWidget);
    final phone = find.widgetWithText(TextField, '联系电话');
    expect(tester.widget<TextField>(phone).controller!.text, 'synthetic-phone');
    await tester.tap(find.text('提交预约'));
    await tester.pumpAndSettle();
    expect(input?.purposeType, 37);
    expect(input?.phone, 'synthetic-phone');
    expect(calls, 2);
  });
  for (final clearContent in [false, true]) {
    testWidgets('研讨室刷新保留草稿，清理内容关闭表单：清理=$clearContent', (tester) async {
      final epoch = ValueNotifier(0);
      addTearDown(epoch.dispose);
      final gate = Completer<FeatureResult>();
      await _open(
        tester,
        _dayDetails,
        [],
        epoch: epoch,
        clearContent: clearContent,
        loadPurposes: (_) => gate.future,
      );
      await tester.tap(_slot('合成研讨室', '08:00–09:00'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('下一步'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(
        find.widgetWithText(TextField, '联系电话'),
        'synthetic-private-draft',
      );
      epoch.value++;
      await tester.pump(const Duration(milliseconds: 400));
      gate.complete(_purposes);
      await tester.pumpAndSettle();
      expect(find.text('填写预约信息'), clearContent ? findsNothing : findsOneWidget);
      expect(
        find.text('synthetic-private-draft'),
        clearContent ? findsNothing : findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('研讨室移动端直接显示原始站点选择，默认读取不采用展示编号', (tester) async {
    final queries = <FeatureQuery>[];
    await _open(tester, const [
      FeatureDetail(
        title: '假标题',
        fields: [FeatureField(label: '站点 ID', value: '999')],
        space: CgyySiteRecord(
          id: 7,
          siteName: '一层',
          venueName: '合成研讨楼',
          campusName: '沙河校区',
        ),
      ),
    ], queries);
    final site = find.byKey(const ValueKey('cgyy-site-7'));
    await tester.ensureVisible(site);
    expect(tester.widget<FilterChip>(site).selected, isTrue);
    expect(queries, hasLength(1));
    expect(queries.single.siteId, 7);
    expect(queries.single.view, FeatureQueryView.cgyyDayInfo);
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets('研讨室房间时段表保留未知状态并在选中后才有下一步', (tester) async {
    final queries = <FeatureQuery>[];
    await _open(tester, _dayDetails, queries);
    expect(find.text('合成研讨室'), findsOneWidget);
    expect(_slot('无时段房间', '09:00–10:00'), findsNothing);
    expect(_slot('合成研讨室', '09:00–10:00'), findsNothing);
    await tester.tap(find.text('只看可预约'));
    await tester.pumpAndSettle();
    expect(find.text('无时段房间'), findsOneWidget);
    expect(_slot('无时段房间', '09:00–10:00'), findsOneWidget);
    expect(_slot('合成研讨室', '09:00–10:00'), findsOneWidget);
    expect(find.text('资格未知'), findsNothing);
    expect(find.text('下一步'), findsNothing);
    await tester.tap(_slot('合成研讨室', '08:00–09:00'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsOneWidget);
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '填写预约信息'), findsOneWidget);
    expect(queries, isEmpty);
  });

  testWidgets('研讨室时段表提交期间按钮展示加载动画且禁用返回，完成后立即关闭表单', (tester) async {
    final submitGate = Completer<ActionResult>();
    final refreshGate = Completer<void>();
    var submitCalls = 0;
    await _open(
      tester,
      _dayDetails,
      [],
      loadPurposes: (_) async => _purposes,
      submit: (_) {
        submitCalls++;
        return submitGate.future;
      },
      onWriteCompleted: (_) => refreshGate.future,
    );
    await _form(tester);
    for (final entry in {
      '联系电话': 'synthetic-phone',
      '预约主题': '合成主题',
      '活动内容': '合成讨论',
      '参与人说明': '合成人员',
    }.entries) {
      final field = find.widgetWithText(TextField, entry.key);
      await tester.ensureVisible(field);
      await tester.enterText(field, entry.value);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('提交预约'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(submitCalls, 1);
    expect(find.text('填写预约信息'), findsOneWidget);
    expect(find.text('正在提交…'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(FilledButton),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    final backButton = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '返回修改时段'),
    );
    expect(backButton.onPressed, isNull);
    await Navigator.of(tester.element(find.text('填写预约信息'))).maybePop();
    await tester.pump();
    expect(find.text('填写预约信息'), findsOneWidget);

    submitGate.complete(
      const ActionResult(
        operation: WriteOperation.cgyySubmitReservation,
        success: true,
        message: '研讨室预约已提交',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('填写预约信息'), findsNothing);
    expect(find.text('研讨室预约已提交'), findsOneWidget);
    refreshGate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('空间预约退出再进后仍可选择校区与楼层', (tester) async {
    final notifier = ValueNotifier<FeatureSnapshot>(
      const FeatureSnapshot(feature: FeatureId.cgyy),
    );
    addTearDown(notifier.dispose);
    var revision = 0;
    final queries = <FeatureQuery>[];

    void respond(FeatureQuery query, {bool recordQuery = true}) {
      queries.add(query);
      revision++;
      final details = switch (query.view) {
        FeatureQueryView.summary => const [
          FeatureDetail(
            title: '新主楼A座',
            space: CgyySiteRecord(
              id: 7,
              siteName: '新主楼A座',
              venueName: '研讨室',
              campusName: '学院路校区',
              queryDate: '2026-09-04',
            ),
          ),
          FeatureDetail(
            title: '实验楼B座',
            space: CgyySiteRecord(
              id: 8,
              siteName: '实验楼B座',
              venueName: '研讨室',
              campusName: '沙河校区',
              queryDate: '2026-09-04',
            ),
          ),
        ],
        FeatureQueryView.cgyyDayInfo => [
          FeatureDetail(
            title: '预约时间',
            space: CgyyDayRecord(
              venueSiteId: query.siteId ?? 7,
              reservationDate: '2026-09-04',
              availableDates: const ['2026-09-04'],
              timeSlots: const [
                CgyyTimePresentation(
                  id: 9,
                  beginTime: '08:00',
                  endTime: '09:00',
                  label: '上午',
                ),
              ],
              spaces: [
                CgyySpacePresentation(
                  spaceId: 4,
                  spaceName: '研讨室-${query.siteId ?? 7}',
                  venueSiteId: query.siteId ?? 7,
                ),
              ],
            ),
          ),
        ],
        _ => const <FeatureDetail>[],
      };
      notifier.value = FeatureSnapshot(
        feature: FeatureId.cgyy,
        status: FeatureLoadStatus.success,
        readContext: FeatureReadContext(
          requestRevision: revision,
          query: recordQuery ? query : null,
        ),
        details: details,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          snapshots: resolvedHomeSnapshots({FeatureId.cgyy: notifier.value}),
          snapshotListenables: {FeatureId.cgyy: notifier},
          onRetryFeature: (feature) async {
            if (feature == FeatureId.cgyy) {
              respond(const FeatureQuery(), recordQuery: false);
            }
          },
          onFeatureQuery: (feature, query) async {
            if (feature == FeatureId.cgyy) respond(query);
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    await openFeature(tester, FeatureId.cgyy);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cgyy-site-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('cgyy-site-8')), findsOneWidget);

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('cgyy-site-7')), findsOneWidget);
    expect(find.byKey(const ValueKey('cgyy-site-8')), findsOneWidget);

    queries.clear();
    await tester.tap(find.byKey(const ValueKey('cgyy-site-8')));
    await tester.pumpAndSettle();
    expect(
      queries.any(
        (q) => q.view == FeatureQueryView.cgyyDayInfo && q.siteId == 8,
      ),
      isTrue,
    );
  });
}

const _dayDetails = [
  FeatureDetail(
    title: '预约时间',
    space: CgyyDayRecord(
      venueSiteId: 7,
      reservationDate: '2026-09-04',
      availableDates: ['2026-09-04'],
      timeSlots: [
        CgyyTimePresentation(
          id: 9,
          beginTime: '08:00',
          endTime: '09:00',
          label: '上午',
        ),
        CgyyTimePresentation(
          id: 3,
          beginTime: '09:00',
          endTime: '10:00',
          label: '上午',
        ),
      ],
      spaces: [
        CgyySpacePresentation(spaceId: 4, spaceName: '合成研讨室', venueSiteId: 7),
        CgyySpacePresentation(spaceId: 5, spaceName: '无时段房间', venueSiteId: 7),
      ],
    ),
  ),
  FeatureDetail(
    title: '合成研讨室 上午',
    space: CgyySlotRecord(
      venueSiteId: 7,
      reservationDate: '2026-09-04',
      spaceId: 4,
      spaceName: '合成研讨室',
      timeId: 9,
      beginTime: '08:00',
      endTime: '09:00',
      reservationStatus: 1,
    ),
    actions: [
      CgyyReserveAction(
        venueSiteId: 7,
        reservationDate: '2026-09-04',
        spaceId: 4,
        timeId: 9,
        timeOrdinal: 0,
        venueSpaceGroupId: null,
        eligibility: ActionEligibility.allowed,
      ),
    ],
  ),
  FeatureDetail(
    title: '合成研讨室 上午',
    space: CgyySlotRecord(
      venueSiteId: 7,
      reservationDate: '2026-09-04',
      spaceId: 4,
      spaceName: '合成研讨室',
      timeId: 3,
      beginTime: '09:00',
      endTime: '10:00',
    ),
  ),
];

Future<void> _open(
  WidgetTester tester,
  List<FeatureDetail> details,
  List<FeatureQuery> queries, {
  Future<FeatureResult> Function(bool)? loadPurposes,
  bool cached = false,
  double width = 402,
  double scale = 1,
  ValueNotifier<int>? epoch,
  bool clearContent = false,
  CgyyReservationExecutor? submit,
  Future<void> Function(WriteOperation)? onWriteCompleted,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final revision = epoch ?? ValueNotifier(0);
  if (epoch == null) addTearDown(revision.dispose);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: ValueListenableBuilder<int>(
        valueListenable: revision,
        builder: (context, value, _) => ShellFixture(
          readCacheEpoch: value,
          businessCacheEpoch: clearContent ? value : 0,
          initialDestination: UiDestination.campus,
          snapshots: {
            for (final id in FeatureId.values)
              id: cached && id == FeatureId.cgyy
                  ? CachedFeatureProjection(
                      feature: id,
                      accountId: 'synthetic',
                      route: ConnectionMode.direct,
                      fetchedAt: DateTime(2026, 9, 22),
                      complete: true,
                      details: details,
                    ).toSnapshot()
                  : FeatureSnapshot(
                      feature: id,
                      status: FeatureLoadStatus.success,
                      resolvedRoute: ConnectionMode.direct,
                      details: id == FeatureId.cgyy ? details : const [],
                    ),
          },
          onFeatureQuery: (_, query) async {
            queries.add(query);
          },
          onCgyyLoadPurposes: loadPurposes,
          onCgyySubmit: submit ?? (_) async => throw StateError('本用例禁止直接提交'),
          onWriteCompleted: onWriteCompleted,
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.cgyy);
}

Future<void> _form(WidgetTester tester) async {
  await tester.tap(_slot('合成研讨室', '08:00–09:00'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('下一步'));
  await tester.pumpAndSettle();
}

const _purposes = FeatureResult.success(
  resolvedRoute: ConnectionMode.webVpn,
  details: [
    FeatureDetail(
      title: '假编号999',
      presentation: CgyyPurposePresentation(
        key: 9,
        name: '合成研讨甲',
        isStaticFallback: true,
      ),
    ),
    FeatureDetail(
      title: '假编号888',
      presentation: CgyyPurposePresentation(
        key: 37,
        name: '合成研讨乙',
        isStaticFallback: true,
      ),
    ),
  ],
);

Finder _slot(String room, String time) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics &&
      (widget.properties.label?.startsWith('$room ') ?? false) &&
      (widget.properties.label?.contains(' $time ') ?? false),
);
