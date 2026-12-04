import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/cgyy/reservation_flow.dart';
import 'package:ubaa_ui/src/write/cgyy/draft.dart';

void main() {
  testWidgets('CGYY 预约表按视口懒加载房间行并保持滚动与选座等价', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    const roomCount = 100;
    const slotCount = 10;
    final times = [
      for (var t = 0; t < slotCount; t++)
        CgyyTimePresentation(
          id: 100 + t,
          beginTime: '${(8 + t).toString().padLeft(2, '0')}:00',
          endTime: '${(9 + t).toString().padLeft(2, '0')}:00',
          label: '时段$t',
        ),
    ];
    final spaces = [
      for (var s = 0; s < roomCount; s++)
        CgyySpacePresentation(
          spaceId: 1000 + s,
          spaceName: '研讨室-$s',
          venueSiteId: 7,
        ),
    ];
    final details = <FeatureDetail>[
      FeatureDetail(
        title: '预约时间',
        presentation: CgyyDayPresentation(
          venueSiteId: 7,
          reservationDate: '2026-09-04',
          availableDates: const ['2026-09-04'],
          timeSlots: times,
          spaces: spaces,
        ),
      ),
      for (var s = 0; s < roomCount; s++)
        for (var t = 0; t < slotCount; t++)
          FeatureDetail(
            title: '研讨室-$s',
            presentation: CgyySlotPresentation(
              venueSiteId: 7,
              reservationDate: '2026-09-04',
              spaceId: 1000 + s,
              spaceName: '研讨室-$s',
              timeId: 100 + t,
              beginTime: times[t].beginTime,
              endTime: times[t].endTime,
              reservationStatus: 1,
            ),
            actions: [
              CgyyReserveAction(
                venueSiteId: 7,
                reservationDate: '2026-09-04',
                spaceId: 1000 + s,
                timeId: 100 + t,
                timeOrdinal: t,
                venueSpaceGroupId: null,
                eligibility: ActionEligibility.allowed,
              ),
            ],
          ),
    ];

    final draft = CgyyFormDraft();
    addTearDown(draft.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CgyyReservationFlow(
            snapshot: FeatureSnapshot(
              feature: FeatureId.cgyy,
              status: FeatureLoadStatus.success,
              resolvedRoute: ConnectionMode.direct,
              details: details,
            ),
            query: const FeatureQuery(view: FeatureQueryView.summary),
            cacheEpoch: 0,
            fallback: const SizedBox(),
            onQuery: (_) async {},
            onRetry: () async {},
            formContext: CgyyFormContext(draft: draft),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 虚拟化后首屏只应构建视口附近行，远低于 100 * 10 = 1000 个单元格按钮。
    expect(find.text('研讨室-0'), findsOneWidget);
    expect(find.text('研讨室-99'), findsNothing);
    expect(find.byType(TextButton).evaluate().length, lessThan(400));

    // 向下滚动后可以看到末尾房间。
    final body = find.byKey(const ValueKey('cgyy-time-body-scroll'));
    final rowsController = tester
        .widget<CustomScrollView>(find.byKey(const ValueKey('cgyy-room-rows')))
        .controller;
    expect(rowsController, isNull);
    for (var i = 0; i < 10 && find.text('研讨室-99').evaluate().isEmpty; i++) {
      await tester.drag(body, const Offset(0, -600));
      await tester.pumpAndSettle();
    }
    expect(find.text('研讨室-99'), findsOneWidget);

    // 横向滚动后，点按被固定在左侧的房间名不会误触其下方滚过的可预约格子。
    await tester.drag(body, const Offset(-100, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('研讨室-99'));
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);

    // 继续横向滚动后表头同步，点击槽位仍可正常选中。
    await tester.drag(body, const Offset(-500, 0));
    await tester.pumpAndSettle();
    final header = find.byKey(const ValueKey('cgyy-time-header-scroll'));
    expect(
      tester.widget<SingleChildScrollView>(header).controller!.offset,
      closeTo(
        tester.widget<SingleChildScrollView>(body).controller!.offset,
        0.01,
      ),
    );
    final slot99 = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          (w.properties.label?.startsWith('研讨室-99 2026-09-04 17:00–18:00') ??
              false),
    );
    await tester.tap(slot99);
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsOneWidget);
  });

  testWidgets('CGYY 重复时段槽位判定为不可预约且不允许选中', (tester) async {
    final draft = CgyyFormDraft();
    addTearDown(draft.dispose);
    const dupSlot = FeatureDetail(
      title: '重复槽位',
      presentation: CgyySlotPresentation(
        venueSiteId: 7,
        reservationDate: '2026-09-04',
        spaceId: 4,
        spaceName: '研讨室A',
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
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CgyyReservationFlow(
            snapshot: const FeatureSnapshot(
              feature: FeatureId.cgyy,
              status: FeatureLoadStatus.success,
              resolvedRoute: ConnectionMode.direct,
              details: [
                FeatureDetail(
                  title: '预约时间',
                  presentation: CgyyDayPresentation(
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
                    ],
                    spaces: [
                      CgyySpacePresentation(
                        spaceId: 4,
                        spaceName: '研讨室A',
                        venueSiteId: 7,
                      ),
                    ],
                  ),
                ),
                dupSlot,
                dupSlot,
              ],
            ),
            query: const FeatureQuery(view: FeatureQueryView.summary),
            cacheEpoch: 0,
            fallback: const SizedBox(),
            onQuery: (_) async {},
            onRetry: () async {},
            formContext: CgyyFormContext(draft: draft),
            onlyAvailable: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cell = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          (w.properties.label?.contains('研讨室A 2026-09-04 08:00–09:00 不可预约') ??
              false),
    );
    expect(cell, findsOneWidget);
    await tester.tap(cell);
    await tester.pumpAndSettle();
    expect(find.text('下一步'), findsNothing);
  });
}
