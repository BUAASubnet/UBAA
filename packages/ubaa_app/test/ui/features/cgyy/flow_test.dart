import 'dart:async';

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show CgyyDayKey, CgyyKey, CgyySitesKey, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('下拉预约表重新读取当前场馆和日期', (tester) async {
    final queries = <CgyyKey>[];
    await _open(tester, day: _dayInfo, queries: queries);
    final day = CgyyDayKey(
      siteId: _dayInfo.venueSiteId,
      date: homeDateKey(homeCampusTime(clock.now())),
    );
    queries.clear();
    await tester.drag(find.text('合成研讨室').first, const Offset(0, 360));
    await tester.pumpAndSettle();
    expect(queries, [day]);
  });

  testWidgets('整页无可用时段提示并允许恢复全部表格', (tester) async {
    await _open(tester, day: _unavailableDay, queries: []);
    expect(find.text('这一天该楼层没有可预约时段'), findsOneWidget);
    await tester.tap(find.text('显示全部时段'));
    await tester.pumpAndSettle();
    expect(_slot('合成研讨室', '09:00–10:00'), findsOneWidget);
    expect(_slot('无时段房间', '09:00–10:00'), findsOneWidget);
  });

  testWidgets('宽屏时段铺满内容宽度，选中汇总随取消更新', (tester) async {
    await _open(tester, day: _dayInfo, queries: [], width: 1400);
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
    await _open(tester, day: _dayInfo, queries: [], scale: 2);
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
      day: _dayInfo,
      queries: [],
      loadPurposes: (_) async {
        if (++calls == 1) {
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '活动类型读取失败',
            message: '合成错误',
            retryable: true,
          );
        }
        return _purposes;
      },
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
    await _open(tester, day: _dayInfo, queries: [], cached: true);
    await tester.tap(find.text('显示全部时段'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('合成研讨室'), findsWidgets);
    expect(find.text('下一步'), findsNothing);
  });

  testWidgets('研讨室用途按原key选择且返回保留选择', (tester) async {
    var calls = 0;
    final queries = <CgyyKey>[];
    CgyySubmitInput? input;
    await _open(
      tester,
      day: _dayInfo,
      queries: queries,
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
    expect(queries.whereType<CgyyDayKey>(), isEmpty);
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
      final gate = Completer<ReadResult<CgyyPurposeTypes>>();
      await _open(
        tester,
        day: _dayInfo,
        queries: [],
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
    final queries = <CgyyKey>[];
    await _open(
      tester,
      sites: const [
        CgyyVenueSite(
          id: 7,
          siteName: '一层',
          venueName: '合成研讨楼',
          campusName: '沙河校区',
        ),
      ],
      queries: queries,
    );
    final site = find.byKey(const ValueKey('cgyy-site-7'));
    await tester.ensureVisible(site);
    expect(tester.widget<FilterChip>(site).selected, isTrue);
    final dayQueries = queries.whereType<CgyyDayKey>().toList();
    expect(dayQueries, hasLength(1));
    expect(dayQueries.single.siteId, 7);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('研讨室房间时段表保留未知状态并在选中后才有下一步', (tester) async {
    final queries = <CgyyKey>[];
    await _open(tester, day: _dayInfo, queries: queries);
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
    expect(queries.whereType<CgyyDayKey>(), isEmpty);
  });

  testWidgets('研讨室提交中禁用返回，成功后立即关闭表单并刷新当前时段表', (tester) async {
    final submitGate = Completer<ActionResult>();
    final refreshGate = Completer<void>();
    final queries = <CgyyKey>[];
    var submitCalls = 0;
    final store = await _open(
      tester,
      day: _dayInfo,
      queries: queries,
      refreshedDay: CgyyDayInfo(
        venueSiteId: _dayInfo.venueSiteId,
        reservationDate: _dayInfo.reservationDate,
        availableDates: _dayInfo.availableDates,
        timeSlots: _dayInfo.timeSlots,
        spaces: const [
          CgyySpaceAvailability(
            spaceId: 4,
            spaceName: '合成研讨室',
            venueSiteId: 7,
            slots: [
              CgyySlotStatus(
                timeId: 9,
                reservationEligibility: ActionEligibility.denied,
              ),
              CgyySlotStatus(
                timeId: 3,
                reservationStatus: 1,
                reservationEligibility: ActionEligibility.allowed,
                reservationTarget: CgyyReservationTarget(
                  venueSiteId: 7,
                  reservationDate: '2026-09-04',
                  spaceId: 4,
                  timeId: 3,
                  venueSpaceGroupId: null,
                  timeOrdinal: 1,
                ),
              ),
            ],
          ),
        ],
      ),
      loadPurposes: (_) async => _purposes,
      submit: (_) {
        submitCalls++;
        return submitGate.future;
      },
      onWriteCompleted: (_) => refreshGate.future,
    );
    await tester.tap(find.text('只看可预约'));
    await tester.pumpAndSettle();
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

    // 会话在提交成功、表单尚未关闭时使预约数据失效。
    store.invalidateDynamicMatching('cgyy');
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
    expect(queries, [
      CgyyDayKey(
        siteId: _dayInfo.venueSiteId,
        date: homeDateKey(homeCampusTime(clock.now())),
      ),
    ]);
    expect(find.text('下一步'), findsNothing);
    await tester.tap(_slot('合成研讨室', '09:00–10:00'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsOneWidget);
    expect(submitCalls, 1);
    refreshGate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('空间预约退出再进后仍可选择校区与楼层', (tester) async {
    final queries = <CgyyKey>[];
    final client = FakeBridgeSessionClient();
    client.onFetchDynamicSlot = (key, _, _) async {
      if (key is CgyyKey) queries.add(key);
      return switch (key) {
        CgyySitesKey() => const ReadResult<List<CgyyVenueSite>>(
          resolvedRoute: ConnectionMode.direct,
          data: [
            CgyyVenueSite(
              id: 7,
              siteName: '新主楼A座',
              venueName: '研讨室',
              campusName: '学院路校区',
            ),
            CgyyVenueSite(
              id: 8,
              siteName: '实验楼B座',
              venueName: '研讨室',
              campusName: '沙河校区',
            ),
          ],
        ),
        CgyyDayKey(:final siteId, :final date) => ReadResult<CgyyDayInfo>(
          resolvedRoute: ConnectionMode.direct,
          data: CgyyDayInfo(
            venueSiteId: siteId,
            reservationDate: date,
            availableDates: [date],
            timeSlots: const [
              CgyyTimeSlot(
                id: 9,
                beginTime: '08:00',
                endTime: '09:00',
                label: '上午',
              ),
            ],
            spaces: [
              CgyySpaceAvailability(
                spaceId: 4,
                spaceName: '研讨室-$siteId',
                venueSiteId: siteId,
                slots: const [],
              ),
            ],
          ),
        ),
        _ => client.defaultDynamicValue(key),
      };
    };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          store: store,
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
    expect(queries.whereType<CgyyDayKey>().any((k) => k.siteId == 8), isTrue);
  });
}

const _defaultSites = <CgyyVenueSite>[
  CgyyVenueSite(id: 7, siteName: '一层', venueName: '合成研讨楼', campusName: '沙河校区'),
];

const _dayInfo = CgyyDayInfo(
  venueSiteId: 7,
  reservationDate: '2026-09-04',
  availableDates: ['2026-09-04'],
  timeSlots: [
    CgyyTimeSlot(id: 9, beginTime: '08:00', endTime: '09:00', label: '上午'),
    CgyyTimeSlot(id: 3, beginTime: '09:00', endTime: '10:00', label: '上午'),
  ],
  spaces: [
    CgyySpaceAvailability(
      spaceId: 4,
      spaceName: '合成研讨室',
      venueSiteId: 7,
      slots: [
        CgyySlotStatus(
          timeId: 9,
          reservationStatus: 1,
          reservationEligibility: ActionEligibility.allowed,
          reservationTarget: CgyyReservationTarget(
            venueSiteId: 7,
            reservationDate: '2026-09-04',
            spaceId: 4,
            timeId: 9,
            venueSpaceGroupId: null,
            timeOrdinal: 0,
          ),
        ),
        CgyySlotStatus(
          timeId: 3,
          reservationEligibility: ActionEligibility.unknown,
        ),
      ],
    ),
    CgyySpaceAvailability(
      spaceId: 5,
      spaceName: '无时段房间',
      venueSiteId: 7,
      slots: [],
    ),
  ],
);

const _unavailableDay = CgyyDayInfo(
  venueSiteId: 7,
  reservationDate: '2026-09-04',
  availableDates: ['2026-09-04'],
  timeSlots: [
    CgyyTimeSlot(id: 9, beginTime: '08:00', endTime: '09:00', label: '上午'),
    CgyyTimeSlot(id: 3, beginTime: '09:00', endTime: '10:00', label: '上午'),
  ],
  spaces: [
    CgyySpaceAvailability(
      spaceId: 4,
      spaceName: '合成研讨室',
      venueSiteId: 7,
      slots: [
        CgyySlotStatus(
          timeId: 3,
          reservationEligibility: ActionEligibility.unknown,
        ),
      ],
    ),
    CgyySpaceAvailability(
      spaceId: 5,
      spaceName: '无时段房间',
      venueSiteId: 7,
      slots: [],
    ),
  ],
);

Future<ResourceStore> _open(
  WidgetTester tester, {
  List<CgyyVenueSite>? sites,
  CgyyDayInfo? day,
  CgyyDayInfo? refreshedDay,
  required List<CgyyKey> queries,
  Future<ReadResult<CgyyPurposeTypes>> Function(bool)? loadPurposes,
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

  final effectiveSites = sites ?? _defaultSites;
  final today = homeDateKey(homeCampusTime(clock.now()));
  final client = FakeBridgeSessionClient();
  client.onFetchDynamicSlot = (key, _, _) async {
    if (key is CgyyKey) queries.add(key);
    return switch (key) {
      CgyySitesKey() => ReadResult<List<CgyyVenueSite>>(
        resolvedRoute: ConnectionMode.direct,
        data: effectiveSites,
      ),
      CgyyDayKey() when day != null => ReadResult<CgyyDayInfo>(
        resolvedRoute: ConnectionMode.direct,
        evidence: cached
            ? DataEvidence(
                accountId: 'synthetic',
                origin: DataOrigin.persisted,
                fetchedAt: DateTime(2026, 9, 22),
                complete: true,
                savedForOffline: true,
              )
            : null,
        data: refreshedDay ?? day,
      ),
      _ => client.defaultDynamicValue(key),
    };
  };
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);

  final sitesResult = ReadResult<List<CgyyVenueSite>>(
    resolvedRoute: ConnectionMode.direct,
    data: effectiveSites,
  );
  store
      .dynamicSlot<ReadResult<List<CgyyVenueSite>>>(const CgyySitesKey())
      .seed(sitesResult, updatedAt: DateTime.now());
  if (day != null) {
    final dayResult = ReadResult<CgyyDayInfo>(
      resolvedRoute: ConnectionMode.direct,
      evidence: cached
          ? DataEvidence(
              accountId: 'synthetic',
              origin: DataOrigin.persisted,
              fetchedAt: DateTime(2026, 9, 22),
              complete: true,
              savedForOffline: true,
            )
          : null,
      data: day,
    );
    store
        .dynamicSlot<ReadResult<CgyyDayInfo>>(
          CgyyDayKey(siteId: day.venueSiteId, date: today),
        )
        .seed(dayResult, updatedAt: DateTime.now());
  }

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
          store: store,
          readCacheEpoch: value,
          businessCacheEpoch: clearContent ? value : 0,
          initialDestination: UiDestination.campus,
          onCgyyLoadPurposes: loadPurposes,
          onCgyySubmit: submit ?? (_) async => throw StateError('本用例禁止直接提交'),
          onWriteCompleted: onWriteCompleted,
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.cgyy);
  return store;
}

Future<void> _form(WidgetTester tester) async {
  await tester.tap(_slot('合成研讨室', '08:00–09:00'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('下一步'));
  await tester.pumpAndSettle();
}

const _purposes = ReadResult<CgyyPurposeTypes>(
  resolvedRoute: ConnectionMode.webVpn,
  data: CgyyPurposeTypes(
    items: <CgyyPurposeType>[
      CgyyPurposeType(key: 9, name: '合成研讨甲'),
      CgyyPurposeType(key: 37, name: '合成研讨乙'),
    ],
    source: CgyyPurposeSource.staticFallback,
  ),
);

Finder _slot(String room, String time) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics &&
      (widget.properties.label?.startsWith('$room ') ?? false) &&
      (widget.properties.label?.contains(' $time ') ?? false),
);
