import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/schedule/access.dart';
import 'package:ubaa_ui/src/features/schedule/content.dart';
import 'package:ubaa_ui/src/features/schedule/detail_view.dart';
import 'package:ubaa_ui/src/features/schedule/flow.dart';
import 'package:ubaa_ui/src/common/read_navigator.dart';
import 'package:ubaa_ui/src/shared/app_bar_slot.dart';

void main() {
  testWidgets('同账号缓存课表与教学周的来源路线不同仍显示日期', (tester) async {
    final harness = _Harness()
      ..evidence = _saved('account')
      ..pending = Future.value(
        FeatureResult.success(
          details: [_week(1), _week(2)],
          resolvedRoute: ConnectionMode.webvpn,
          evidence: _saved('account'),
        ),
      );
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.headerDateLabels.first, '9-7');
    harness.query = harness.query.copyWith(week: 2);
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.headerDateLabels.first, '9-14');
    expect(harness.loads, 1);
  });

  testWidgets('切换周次立即显示元数据日期，保留正文快照；跨学期和路线不混用', (tester) async {
    final harness = _Harness();
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.header?.number, 1);
    harness.query = const FeatureQuery(
      view: FeatureQueryView.scheduleWeek,
      term: 'term',
      week: 2,
    );
    harness.status = FeatureLoadStatus.loading;
    harness.route = null;
    await tester.pumpWidget(harness.build());
    await tester.pump();
    expect(harness.header?.number, 2);
    expect(harness.header?.headerDateLabels.first, '9-14');
    expect(find.text('第2周'), findsOneWidget);
    expect(find.text('原有正文'), findsOneWidget);

    harness.route = ConnectionMode.webvpn;
    await tester.pumpWidget(harness.build());
    expect(harness.header, isNull);
    harness.status = FeatureLoadStatus.success;
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    expect(harness.loads, 2);
    expect(harness.header?.headerDateLabels.first, '10-5');

    harness.query = const FeatureQuery(
      view: FeatureQueryView.scheduleWeek,
      term: 'other',
      week: 2,
    );
    harness.status = FeatureLoadStatus.loading;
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
    expect(harness.header?.number, 1);
    harness.epoch++;
    harness.status = FeatureLoadStatus.loading;
    await tester.pumpWidget(harness.build(key: key));
    expect(harness.header, isNull);
  });

  testWidgets('课表正文左右滑动切换周次', (tester) async {
    final harness = _Harness();
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    await tester.fling(find.text('原有正文'), const Offset(-200, 0), 900);
    await tester.pumpAndSettle();
    expect(harness.queries.map((q) => q.week), [2]);
    await tester.fling(find.text('原有正文'), const Offset(200, 0), 900);
    await tester.pumpAndSettle();
    expect(harness.queries.map((q) => q.week), [2], reason: '第1周没有上一周');
  });

  testWidgets('旧路线迟到元数据不能覆盖新路线', (tester) async {
    final pending = Completer<FeatureResult>();
    final harness = _Harness()..pending = pending.future;
    await tester.pumpWidget(harness.build());
    await tester.pump();
    harness.route = ConnectionMode.webvpn;
    harness.pending = null;
    await tester.pumpWidget(harness.build());
    await tester.pumpAndSettle();
    pending.complete(
      FeatureResult.success(
        details: [_week(1)],
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    await tester.pumpAndSettle();
    expect(harness.header?.headerDateLabels.first, '10-5');
  });

  testWidgets('学期列表返回后顶栏选择学期按钮展示当前学期名称', (tester) async {
    final slots = ValueNotifier<Map<FeatureId, Widget>>({});
    var query = const FeatureQuery(view: FeatureQueryView.scheduleTerms);
    var snapshot = FeatureSnapshot(
      feature: FeatureId.schedule,
      status: FeatureLoadStatus.success,
      readContext: FeatureReadContext(
        query: const FeatureQuery(view: FeatureQueryView.scheduleTerms),
        requestRevision: 1,
      ),
      details: const [
        FeatureDetail(
          title: '2026-2027-1',
          presentation: TermPresentation(
            code: 'term',
            selected: true,
            index: 0,
          ),
        ),
      ],
    );
    late StateSetter update;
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
            body: StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return ScheduleFlow(
                  query: query,
                  visible: true,
                  epoch: 0,
                  snapshot: snapshot,
                  loadTerms: (_) async => const FeatureResult.empty(),
                  loadWeeks: (_, _) async =>
                      FeatureResult.success(details: [_week(1)]),
                  onQuery: (next) async {
                    update(() {
                      query = next;
                      snapshot = FeatureSnapshot(
                        feature: FeatureId.schedule,
                        status: FeatureLoadStatus.success,
                        readContext: FeatureReadContext(
                          query: next,
                          requestRevision: 2,
                        ),
                      );
                    });
                  },
                  child: const Text('课表正文'),
                );
              },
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

    FeatureSnapshot weekSnapshot(int week, int revision) => FeatureSnapshot(
      feature: FeatureId.schedule,
      status: FeatureLoadStatus.success,
      resolvedRoute: ConnectionMode.direct,
      readContext: FeatureReadContext(
        query: FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: 'term',
          week: week,
        ),
        requestRevision: revision,
      ),
      details: [
        FeatureDetail(
          title: '第$week周课程',
          presentation: const ScheduleCoursePresentation(
            courseCode: 'CODE-1',
            dayOfWeek: 1,
            beginSection: 1,
            endSection: 2,
          ),
        ),
      ],
    );

    var revision = 1;
    var snapshot = weekSnapshot(1, revision);
    late StateSetter update;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              update = setState;
              return FeatureReadNavigator(
                snapshot: snapshot,
                cacheEpoch: 0,
                onExit: () {},
                onRetry: () async {},
                onVisibleSnapshot: (_, _) {},
                onQuery: (query) async {
                  update(() {
                    snapshot = weekSnapshot(query.week ?? 1, ++revision);
                  });
                },
                pageBuilder: (page) => ScheduleDetailView.forPage(
                  page,
                  access: ScheduleDetailAccess(
                    loadWeeks: (_, _) async => FeatureResult.success(
                      details: [_week(1), _week(2)],
                      resolvedRoute: ConnectionMode.direct,
                    ),
                  ),
                  visible: true,
                  readCacheEpoch: 0,
                ),
              );
            },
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

FeatureDetail _week(int n, {bool vpn = false}) => FeatureDetail(
  title: '第$n周',
  presentation: WeekPresentation(
    requestTerm: 'term',
    responseTerm: 'term',
    number: n,
    current: n == 1,
    startDate: vpn
        ? '2026-10-05'
        : n == 1
        ? '2026-09-07'
        : '2026-09-14',
    endDate: '',
  ),
);

class _Harness {
  FeatureQuery query = const FeatureQuery(
    view: FeatureQueryView.scheduleWeek,
    term: 'term',
    week: 1,
  );
  FeatureLoadStatus status = FeatureLoadStatus.success;
  ConnectionMode? route = ConnectionMode.direct;
  DataEvidence? evidence;
  int epoch = 0, loads = 0;
  List<FeatureDetail>? metadata;
  Future<FeatureResult>? pending;
  WeekPresentation? header;
  final queries = <FeatureQuery>[];
  Widget build({Key? key}) => MaterialApp(
    home: Scaffold(
      body: ScheduleFlow(
        key: key,
        query: query,
        visible: true,
        epoch: epoch,
        onQuery: (q) async => queries.add(q),
        snapshot: FeatureSnapshot(
          feature: FeatureId.schedule,
          status: status,
          resolvedRoute: route,
          evidence: evidence,
          readContext: FeatureReadContext(query: query, requestRevision: 1),
        ),
        loadWeeks: (_, _) async {
          loads++;
          return pending ??
              FeatureResult.success(
                details:
                    metadata ??
                    [
                      _week(1, vpn: route == ConnectionMode.webvpn),
                      _week(2, vpn: route == ConnectionMode.webvpn),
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
