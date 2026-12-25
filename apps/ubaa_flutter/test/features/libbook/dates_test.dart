import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        LibbookAreasKey,
        LibbookSeatsKey,
        LibbookKey,
        LibbookLibrariesKey,
        LibbookAreaDetailKey;
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/libbook/data.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  for (final width in [402.0, 900.0]) {
    testWidgets('座位刷新同步重读楼馆和分区汇总且保留所选日期 $width', (tester) async {
      final backend = await _open(tester, width: width);
      await _secondDay(tester);
      final before = backend.trace.libraryReads.length;
      final selected = backend.trace.libraryReads.last as LibbookSeatsKey;
      backend.refreshedFree = 7;
      await tapVisible(tester, find.byTooltip('刷新当前查询'));
      expect(backend.trace.libraryReads.skip(before), [
        isA<LibbookLibrariesKey>(),
        isA<LibbookAreasKey>(),
        isA<LibbookAreaDetailKey>(),
        isA<LibbookSeatsKey>(),
      ]);
      expect(backend.trace.libraryReads.last, selected);
      expect(
        backend.trace.libraryReads[before],
        LibbookLibrariesKey(selected.day),
      );
      expect(find.textContaining('一层 · 空 7/20'), findsWidgets);
      expect(find.textContaining('空 7/10'), findsWidgets);
      expect(backend.trace.preparedSeats, isEmpty);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
    testWidgets('进入分区自动读取首日首时段并只显示可预约座位 $width', (tester) async {
      final backend = await _open(tester, width: width);
      expect(backend.trace.libraryReads, [
        isA<LibbookLibrariesKey>(),
        isA<LibbookAreasKey>(),
        isA<LibbookAreaDetailKey>(),
        isA<LibbookSeatsKey>(),
      ]);
      final query = backend.trace.libraryReads.last as LibbookSeatsKey;
      expect(query.day, '2026-09-04');
      expect(
        [query.segment, query.startTime, query.endTime],
        ['first-slot', '08:00', '10:00'],
      );
      expect(find.widgetWithText(Card, 'A1'), findsOneWidget);
      expect(find.widgetWithText(Card, 'A2'), findsNothing);
      expect(find.widgetWithText(Card, 'A3'), findsNothing);
      expect(backend.trace.preparedSeats, isEmpty);
      expect(backend.trace.commitCalls, 0);
    });
  }
  testWidgets('汇总刷新失败不继续读取座位，也不清空已有馆区选择', (tester) async {
    final backend = await _open(tester);
    final before = backend.trace.libraryReads.length;
    backend.trace.failNext = true;
    await tapVisible(tester, find.byTooltip('刷新当前查询'));
    expect(backend.trace.libraryReads.skip(before), [
      isA<LibbookLibrariesKey>(),
    ]);
    expect(find.text('重试'), findsOneWidget);
    expect(backend.trace.preparedSeats, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('刷新汇总挂起后离开页面不再扩展分区座位读取', (tester) async {
    final backend = await _open(tester);
    final before = backend.trace.libraryReads.length;
    final gate = Completer<void>();
    backend.trace.pending = gate;
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    gate.complete();
    await tester.pumpAndSettle();
    expect(backend.trace.libraryReads.skip(before), [
      isA<LibbookLibrariesKey>(),
    ]);
    expect(find.widgetWithText(Card, FeatureId.libbook.title), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('刷新后座位不可预约时清除原选择且展示可用座位为空', (tester) async {
    final backend = await _open(tester);
    await tapVisible(tester, find.widgetWithText(Card, 'A1'));
    expect(find.byType(BottomSheet), findsOneWidget);
    await _dismissSeatSheet(tester);
    backend.noAvailableSeats = true;
    await tapVisible(tester, find.byTooltip('刷新当前查询'));
    expect(find.text('当前分区暂无可预约座位'), findsOneWidget);
    expect(find.text('已选座位：A1'), findsNothing);
    expect(find.text('预约此座位'), findsNothing);
    expect(backend.trace.preparedSeats, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('窄屏大字和键盘占位下可滚动选择座位并直接提交', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.resetViewInsets);
    final backend = await _open(tester, width: 360);
    await tapVisible(tester, find.widgetWithText(Card, 'A1'));
    await tapVisible(tester, find.text('预约此座位'));
    expect(backend.trace.preparedSeats.single.seatId, 'canonical-seat-0');
    expect(backend.trace.commitCalls, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('正文切换日期自动取同日时段且准备保留完整canonical目标', (tester) async {
    final backend = await _open(tester);
    final before = backend.trace.libraryReads.length;
    await _secondDay(tester);
    expect(backend.trace.libraryReads, hasLength(before + 1));
    final query = backend.trace.libraryReads.last as LibbookSeatsKey;
    expect(query.day, '2026-09-05');
    expect(
      [query.segment, query.startTime, query.endTime],
      ['second-slot', '14:00', '16:00'],
    );
    await tapVisible(tester, find.widgetWithText(Card, 'A1'));
    await tapVisible(tester, find.text('预约此座位'));
    final action = backend.trace.preparedSeats.single;
    expect(
      [
        action.areaId,
        action.seatId,
        action.day,
        action.segment,
        action.startTime,
        action.endTime,
      ],
      [
        'library-a-floor-1-area-1',
        'canonical-seat-0',
        '2026-09-05',
        'second-slot',
        '14:00',
        '16:00',
      ],
    );
    expect(backend.trace.commitCalls, 1);
  });
  testWidgets('同日切换时段自动查询且清除原座位选择', (tester) async {
    final backend = await _open(
      tester,
      days: [
        LibbookDaySchedulePresentation(
          bookStart: '00:00',
          bookEnd: '23:59',
          bookClose: '23:59',
          day: '2026-09-04',
          timeSlots: [
            ..._defaultDays.first.timeSlots,
            ..._defaultDays.last.timeSlots,
          ],
        ),
      ],
    );
    await tapVisible(tester, find.widgetWithText(Card, 'A1'));
    expect(find.byType(BottomSheet), findsOneWidget);
    await _dismissSeatSheet(tester);
    await tapVisible(tester, _choice('时段', '次日时段 14:00–16:00'));
    expect(
      (backend.trace.libraryReads.last as LibbookSeatsKey).segment,
      'second-slot',
    );
    expect(
      (backend.trace.libraryReads.last as LibbookSeatsKey).day,
      '2026-09-04',
    );
    expect(find.text('已选座位：A1'), findsNothing);
  });
  for (final parent in ['楼馆', '楼层', '分区']) {
    testWidgets('切换$parent 自动加载新分区座位且清除旧选择', (tester) async {
      final backend = await _open(tester, width: 402);
      await tapVisible(tester, find.widgetWithText(Card, 'A1'));
      expect(find.byType(BottomSheet), findsOneWidget);
      await _dismissSeatSheet(tester);
      if (parent == '楼馆') await tapVisible(tester, find.byTooltip('切换楼馆'));
      await tapVisible(tester, switch (parent) {
        '楼馆' => find.widgetWithText(CheckedPopupMenuItem<String>, '合成乙馆'),
        '楼层' => find.textContaining('二层 · 空 2/20').last,
        _ => find.textContaining('安静阅览区 2').last,
      });
      expect(backend.trace.libraryReads.last, isA<LibbookSeatsKey>());
      expect(
        (backend.trace.libraryReads.last as LibbookSeatsKey).areaId,
        switch (parent) {
          '楼馆' => 'library-b-floor-1-area-1',
          '楼层' => 'library-a-floor-2-area-1',
          _ => 'library-a-floor-1-area-2',
        },
      );
      expect(find.text('已选座位：A1'), findsNothing);
      expect(backend.trace.preparedSeats, isEmpty);
    });
  }
  testWidgets('切换日期挂起时旧座位失效，返回后迟到结果不扩展读取链', (tester) async {
    final backend = await _open(tester);
    await tapVisible(tester, find.widgetWithText(Card, 'A1'));
    expect(find.byType(BottomSheet), findsOneWidget);
    await _dismissSeatSheet(tester);
    await tester.ensureVisible(_choice('日期', '9月5日'));
    await tester.pumpAndSettle();
    final gate = Completer<void>();
    backend.trace.pending = gate;
    await tester.tap(_choice('日期', '9月5日'));
    await tester.pump();
    expect(find.text('已选座位：A1'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    final before = backend.trace.libraryReads.length;
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, FeatureId.libbook.title), findsOneWidget);
    expect(backend.trace.libraryReads, hasLength(before));
    expect(backend.trace.preparedSeats, isEmpty);
  });
  for (final entry in <String, List<LibbookDaySchedulePresentation>>{
    '当前分区暂无可用日期。': [],
    '当前日期暂无可用时段。': [
      const LibbookDaySchedulePresentation(
        bookStart: '00:00',
        bookEnd: '23:59',
        bookClose: '23:59',
        day: '2026-09-04',
        timeSlots: [],
      ),
    ],
    '时段信息不完整或重复，请刷新后重试。': [
      const LibbookDaySchedulePresentation(
        bookStart: '00:00',
        bookEnd: '23:59',
        bookClose: '23:59',
        day: '2026-09-04',
        timeSlots: [
          LibbookTimeSlotPresentation(
            id: 'broken',
            start: '08:00',
            end: '',
            label: '缺失',
          ),
        ],
      ),
    ],
    '日期信息无法唯一确认，请刷新后重试。': [_defaultDays.first, _defaultDays.first],
  }.entries) {
    testWidgets('不完整日程不猜查询参数：${entry.key}', (tester) async {
      final backend = await _open(tester, days: entry.value);
      expect(
        find.text(entry.key),
        entry.key.contains('不完整') || entry.key.contains('唯一')
            ? findsNothing
            : findsOneWidget,
      );
      expect(backend.trace.libraryReads.whereType<LibbookSeatsKey>(), isEmpty);
      expect(backend.trace.preparedSeats, isEmpty);
    });
  }
  testWidgets('座位失败显示重试并保留同一日期时段', (tester) async {
    final backend = await _open(tester);
    backend.trace.failNext = true;
    await _secondDay(tester);
    final requested = backend.trace.libraryReads.last;
    expect(find.text('重试'), findsOneWidget);
    await tapVisible(tester, find.text('重试'));
    expect(backend.trace.libraryReads.last, requested);
    expect(find.widgetWithText(Card, 'A1'), findsOneWidget);
    expect(backend.trace.preparedSeats, isEmpty);
  });
}

Future<void> _secondDay(WidgetTester tester) async {
  await tapVisible(tester, _choice('日期', '9月5日'));
}

Future<void> _dismissSeatSheet(WidgetTester tester) async {
  final barrier = tester.getTopLeft(find.byType(ModalBarrier).last);
  await tester.tapAt(barrier + const Offset(8, 8));
  await tester.pumpAndSettle();
}

Finder _choice(String group, String text) => find.descendant(
  of: find.byKey(ValueKey('libbook-choice-$group')),
  matching: find.widgetWithText(ChoiceChip, text),
);

final class _SeatSchedule {
  _SeatSchedule(this.days);
  final trace = LibraryTrace();
  final List<LibbookDaySchedulePresentation> days;
  bool noAvailableSeats = false;
  int? refreshedFree;
  FeatureResult transform(LibbookKey query, FeatureResult result) {
    if (refreshedFree != null &&
        (query is LibbookLibrariesKey || query is LibbookAreasKey)) {
      return FeatureResult.success(
        resolvedRoute: ConnectionMode.direct,
        details: [
          for (final d in result.details)
            FeatureDetail(
              title: d.title,
              space: switch (d.space) {
                LibbookLibraryRecord p => LibbookLibraryRecord(
                  id: p.id,
                  name: p.name,
                  queryDate: p.queryDate,
                  freeNum: refreshedFree!,
                  totalNum: p.totalNum,
                  storeys: [
                    for (final f in p.storeys)
                      LibbookStoreyPresentation(
                        id: f.id,
                        name: f.name,
                        freeNum: refreshedFree!,
                        totalNum: f.totalNum,
                      ),
                  ],
                ),
                LibbookAreaRecord p => LibbookAreaRecord(
                  id: p.id,
                  name: p.name,
                  areaName: p.areaName,
                  premisesId: p.premisesId,
                  storeyId: p.storeyId,
                  freeNum: refreshedFree!,
                  totalNum: p.totalNum,
                  queryDate: p.queryDate,
                ),
                _ => d.space,
              },
            ),
        ],
      );
    }
    if (noAvailableSeats && query is LibbookSeatsKey) {
      return FeatureResult.success(
        summary: '合成不可预约座位',
        resolvedRoute: ConnectionMode.direct,
        details: result.details
            .where((d) => (d.space! as LibbookSeatRecord).status != 1)
            .toList(),
      );
    }
    if (result.details.isEmpty || query is! LibbookAreaDetailKey) {
      return result;
    }
    return FeatureResult.success(
      summary: '合成分区日程',
      resolvedRoute: ConnectionMode.direct,
      details: [
        FeatureDetail(
          title: '错误展示分区',
          space: LibbookAreaScheduleRecord(
            id: query.areaId,
            name: '合成分区',
            days: days,
          ),
        ),
      ],
    );
  }
}

Future<_SeatSchedule> _open(
  WidgetTester tester, {
  double width = 900,
  String state = 'normal',
  List<LibbookDaySchedulePresentation> days = _defaultDays,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final backend = _SeatSchedule(days);
  await tester.pumpWidget(
    UbaaFlutterApp(
      preferenceValues: acceptedPrivacyPreferences(),
      backend: createLibraryAdapter(
        state: state,
        trace: backend.trace,
        transform: backend.transform,
      ),
      credentialVault: MemoryCredentialVault(),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'synthetic',
          username: 'synthetic',
        ),
      ),
      initialDestination: UiDestination.campus,
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.widgetWithText(Card, FeatureId.libbook.title));
  return backend;
}

const _defaultDays = [
  LibbookDaySchedulePresentation(
    bookStart: '00:00',
    bookEnd: '23:59',
    bookClose: '23:59',
    day: '2026-09-04',
    timeSlots: [
      LibbookTimeSlotPresentation(
        id: 'first-slot',
        start: '08:00',
        end: '10:00',
        label: '首日时段',
      ),
    ],
  ),
  LibbookDaySchedulePresentation(
    bookStart: '00:00',
    bookEnd: '23:59',
    bookClose: '23:59',
    day: '2026-09-05',
    timeSlots: [
      LibbookTimeSlotPresentation(
        id: 'second-slot',
        start: '14:00',
        end: '16:00',
        label: '次日时段',
      ),
    ],
  ),
];
