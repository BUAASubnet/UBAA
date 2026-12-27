import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/schedule/content.dart';
import 'package:ubaa_app/src/ui/features/schedule/flow.dart';
import 'package:ubaa_app/src/ui/features/schedule/page.dart';
import 'package:ubaa_app/src/ui/shared/app_bar_slot.dart';

void main() {
  testWidgets('同账号缓存课表与教学周的来源路线不同仍显示日期', (tester) async {
    final harness = _Harness()
      ..pending = Future.value(
        ReadResult<List<Week>>(
          data: [_week(1), _week(2)],
          resolvedRoute: ConnectionMode.webVpn,
          evidence: _saved('account'),
        ),
      );
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.headerDateLabels.first, '9-7');
    harness.week = 2;
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.headerDateLabels.first, '9-14');
    expect(harness.loads, 1);
  });

  testWidgets('切换周次立即显示元数据日期，保留正文快照；跨学期不混用', (tester) async {
    final harness = _Harness();
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.serialNumber, 1);
    harness.week = 2;
    harness.loading = true;
    harness.settled = false;
    await tester.pumpWidget(harness.build());
    await tester.pump();
    expect(harness.header?.serialNumber, 2);
    expect(harness.header?.headerDateLabels.first, '9-14');
    expect(find.text('第2周'), findsOneWidget);
    expect(find.text('原有正文'), findsOneWidget);

    harness.term = 'other';
    harness.week = 2;
    harness.loading = true;
    harness.settled = false;
    await tester.pumpWidget(harness.build());
    expect(harness.header, isNull);
    expect(find.text('第2周'), findsOneWidget);
  });

  testWidgets('缺少或重复元数据只显示目标周数，账号切换丢弃旧元数据', (tester) async {
    for (final duplicate in [false, true]) {
      final harness = _Harness()
        ..metadata = duplicate ? [_week(1), _week(1)] : [];
      await tester.pumpWidget(harness.build(key: UniqueKey()));
      await tester.pumpAndSettle();
      expect(harness.header, isNull);
      expect(find.text('第1周'), findsOneWidget);
    }
    final harness = _Harness();
    final key = UniqueKey();
    await tester.pumpWidget(harness.build(key: key));
    await tester.pumpAndSettle();
    expect(harness.header?.serialNumber, 1);
    harness.epoch++;
    harness.loading = true;
    harness.settled = false;
    await tester.pumpWidget(harness.build(key: key));
    expect(harness.header, isNull);
  });

  testWidgets('课表正文左右滑动切换周次', (tester) async {
    final harness = _Harness();
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    await tester.fling(find.text('原有正文'), const Offset(-200, 0), 900);
    await tester.pumpAndSettle();
    expect(harness.selectedWeeks, [2]);
    await tester.fling(find.text('原有正文'), const Offset(200, 0), 900);
    await tester.pumpAndSettle();
    expect(harness.selectedWeeks, [2], reason: '第1周没有上一周');

    // 处于学期末周（第2周）时禁用下一周，防止无限向后翻到不存在的周次。
    harness.week = 2;
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('下一周'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    await tester.fling(find.text('原有正文'), const Offset(-200, 0), 900);
    await tester.pumpAndSettle();
    expect(harness.selectedWeeks, [2]);
  });

  testWidgets('学期列表返回后顶栏选择学期按钮展示当前学期名称', (tester) async {
    final slots = ValueNotifier<Map<FeatureId, Widget>>({});
    addTearDown(slots.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: UiAppBarSlot(
          slot: slots,
          child: Scaffold(
            appBar: AppBar(
              actions: [
                ValueListenableBuilder<Map<FeatureId, Widget>>(
                  valueListenable: slots,
                  builder: (_, map, _) =>
                      map[FeatureId.schedule] ?? const SizedBox.shrink(),
                ),
              ],
            ),
            body: ScheduleFlow(
              term: 'term',
              week: 1,
              terms: const [
                Term(
                  itemCode: 'term',
                  itemName: '2026-2027-1',
                  selected: true,
                  itemIndex: 0,
                ),
              ],
              visible: true,
              epoch: 0,
              loadTerms: (_) async => const ReadResult<List<Term>>(data: []),
              loadWeeks: (_, _) async =>
                  ReadResult<List<Week>>(data: [_week(1)]),
              child: const Text('课表正文'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('选择学期'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byTooltip('选择学期'),
        matching: find.text('2026-2027-1'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('切换周次保留课表正文状态与滚动位置，不整树销毁重建', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 700);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = ResourceStore();
    addTearDown(store.dispose);
    ReadResult<WeeklySchedule> weekSchedule(int week) =>
        ReadResult<WeeklySchedule>(
          resolvedRoute: ConnectionMode.direct,
          data: WeeklySchedule(
            code: '$week',
            name: '第$week周',
            sectionTimes: const [],
            arrangedList: [
              CourseClass(
                courseCode: 'CODE-1',
                courseName: '第$week周课程',
                dayOfWeek: 1,
                beginSection: 1,
                endSection: 2,
              ),
            ],
          ),
        );
    final now = DateTime.now();
    store
        .dynamicSlot<ReadResult<WeeklySchedule>>(
          const ScheduleWeekKey(term: 'term', week: 1),
        )
        .seed(weekSchedule(1), updatedAt: now);
    store
        .dynamicSlot<ReadResult<WeeklySchedule>>(
          const ScheduleWeekKey(term: 'term', week: 2),
        )
        .seed(weekSchedule(2), updatedAt: now);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SchedulePage(
            store: store,
            cacheEpoch: 0,
            initialTerm: 'term',
            initialWeek: 1,
            loadTerms: (_) async => const ReadResult<List<Term>>(data: []),
            loadWeeks: (_, _) async => ReadResult<List<Week>>(
              data: [_week(1), _week(2)],
              resolvedRoute: ConnectionMode.direct,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final beforeState = tester.state(find.byType(ScheduleContent));
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('schedule-grid-scroll')),
      matching: find.byType(Scrollable),
    );
    tester.state<ScrollableState>(scrollable).position.jumpTo(120);
    await tester.pump();
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 120);

    await tester.tap(find.byTooltip('下一周'));
    await tester.pumpAndSettle();

    expect(find.text('第2周课程'), findsOneWidget);
    expect(
      tester.state(find.byType(ScheduleContent)),
      same(beforeState),
      reason: '切周不应销毁重建 ScheduleContent',
    );
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 120);
  });
}

Week _week(int n, {bool vpn = false}) => Week(
  term: 'term',
  serialNumber: n,
  name: '第$n周',
  curWeek: n == 1,
  startDate: vpn
      ? '2026-10-05'
      : n == 1
      ? '2026-09-07'
      : '2026-09-14',
  endDate: '',
);

class _Harness {
  String term = 'term';
  int week = 1;
  bool loading = false;
  bool settled = true;
  ConnectionMode? route = ConnectionMode.direct;
  int epoch = 0, loads = 0;
  List<Week>? metadata;
  Future<ReadResult<List<Week>>>? pending;
  Week? header;
  final selectedWeeks = <int>[];
  Widget build({Key? key}) => MaterialApp(
    home: Scaffold(
      body: ScheduleFlow(
        key: key,
        term: term,
        week: week,
        visible: true,
        epoch: epoch,
        loading: loading,
        settled: settled,
        onSelectWeek: (_, w) async => selectedWeeks.add(w),
        loadWeeks: (_, _) async {
          loads++;
          return pending ??
              ReadResult<List<Week>>(
                data:
                    metadata ??
                    [
                      _week(1, vpn: route == ConnectionMode.webVpn),
                      _week(2, vpn: route == ConnectionMode.webVpn),
                    ],
                resolvedRoute: route,
              );
        },
        child: Builder(
          builder: (context) {
            header = ScheduleWeekScope.of(context);
            return const Text('原有正文');
          },
        ),
      ),
    ),
  );
}

DataEvidence _saved(String account) => DataEvidence(
  accountId: account,
  origin: DataOrigin.persisted,
  fetchedAt: DateTime.utc(2026, 11, 13),
  complete: true,
  savedForOffline: true,
);
