import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/detail_list.dart';
import 'package:ubaa_app/src/ui/common/paged_results.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/write_harness.dart';

void main() {
  testWidgets('退选资格被拒绝时已选列表与详情按钮均不可点击', (tester) async {
    await _open(tester, const [
      FeatureDetail(
        title: '退选已截止课程',
        presentation: BykcChosenPresentation(
          recordId: 9001,
          courseId: 7,
          courseName: '退选已截止课程',
          courseStartDate: '2999-01-01 08:00:00',
          courseCancelEndDate: '2000-01-01 00:00:00',
        ),
        actions: [
          BykcDeselectAction(
            courseId: 7,
            eligibility: ActionEligibility.denied,
          ),
        ],
      ),
    ], view: FeatureQueryView.bykcChosenCourses);
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '退选'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.widgetWithText(Card, '退选已截止课程'));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(OutlinedButton, '退选');
    await tester.ensureVisible(button);
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('确认退选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('博雅缓存转在线及续载保留首屏，筛选和搜索保持课程相对顺序', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    FeatureDetail course(int id, String start, BykcCourseStatus status) =>
        FeatureDetail(
          title: '合成课程$id',
          presentation: BykcCoursePresentation(
            id: id,
            courseName: '合成课程$id',
            courseStartDate: start,
            status: status,
          ),
        );
    final first = [
      course(1, '2026-11-18 19:00:00', BykcCourseStatus.preview),
      course(2, '2026-11-01 19:00:00', BykcCourseStatus.expired),
      course(3, '2026-11-20 19:00:00', BykcCourseStatus.preview),
    ];
    FeatureSnapshot page(int number, List<FeatureDetail> details) =>
        FeatureSnapshot(
          feature: FeatureId.bykc,
          status: FeatureLoadStatus.success,
          resolvedRoute: ConnectionMode.direct,
          pagination: FeaturePagination(page: number, size: 3, total: 4),
          details: details,
        );
    final feed = PagedResults();
    Future<void> show(FeatureSnapshot snapshot, {String filter = ''}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BykcDetailList(details: snapshot.details, filter: filter),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    const query = FeatureQuery(page: 1);
    final cached = CachedFeatureProjection(
      feature: FeatureId.bykc,
      accountId: 'synthetic',
      route: ConnectionMode.direct,
      fetchedAt: DateTime(2026, 11, 12),
      complete: true,
      query: query,
      pagination: page(1, first).pagination,
      details: first,
    ).toSnapshot();
    await show(feed.accept(cached, query));
    final top = tester.getTopLeft(find.text('合成课程1')).dy;
    expect(find.text('合成课程2'), findsNothing);
    final online = feed.accept(page(1, first), query);
    await show(online);
    expect(tester.getTopLeft(find.text('合成课程1')).dy, top);
    final next = feed.begin(online, query);
    expect(next?.page, 2);
    final merged = feed.accept(
      page(2, [course(4, '2026-11-12 19:00:00', BykcCourseStatus.full)]),
      next,
    );
    await show(merged);
    expect(tester.getTopLeft(find.text('合成课程1')).dy, top);
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      0,
    );
    await show(merged, filter: '合成课程');
    final positions = [
      1,
      3,
      4,
    ].map((id) => tester.getTopLeft(find.text('合成课程$id')).dy).toList();
    expect(positions, [...positions]..sort());
    expect(find.text('合成课程2'), findsNothing);
  });
  testWidgets('博雅卡片正文仍进入详情且列表显示选课入口', (tester) async {
    final queries = <FeatureQuery>[];
    await _open(tester, const [
      FeatureDetail(
        title: '兼容假标题',
        presentation: BykcCoursePresentation(
          id: 7,
          courseName: '合成博雅课',
          status: BykcCourseStatus.available,
          courseTeacher: '合成教师',
          coursePosition: '合成教室',
          courseStartDate: '2026-09-09 08:00:00',
          courseEndDate: '2026-09-09 10:00:00',
          courseCurrentCount: 1,
          courseMaxCount: 3,
        ),
        fields: [FeatureField(label: '课程 ID', value: '999')],
        actions: [
          BykcSelectAction(courseId: 7, eligibility: ActionEligibility.allowed),
        ],
        readNavigation: FeatureReadNavigation(
          feature: FeatureId.bykc,
          query: FeatureQuery(view: FeatureQueryView.bykcDetail, courseId: '7'),
        ),
      ),
    ], queries: queries);
    expect(find.text('合成博雅课'), findsOneWidget);
    expect(find.textContaining('合成教室'), findsOneWidget);
    expect(find.textContaining('08:00'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '选课'), findsOneWidget);
    expect(find.text('999'), findsNothing);
    // 列表只常驻搜索框；课程详情经卡片进入，不提供手填课程 ID。
    expect(find.byType(TextField), findsOneWidget);
    expect(searchField, findsOneWidget);
    await tester.tap(find.widgetWithText(Card, '合成博雅课'));
    await tester.pump();
    expect(queries.single.courseId, '7');
    expect(queries.single.view, FeatureQueryView.bykcDetail);
  });
  testWidgets('博雅有效次数为零仍显示，分类达标不由前端重算', (tester) async {
    await _open(tester, const [
      FeatureDetail(
        title: '总体净有效次数',
        presentation: BykcStatisticsPresentation(totalValidCount: 0),
      ),
      FeatureDetail(
        title: '分类',
        presentation: BykcCategoryPresentation(
          categoryName: '博雅课程',
          subCategoryName: '美育',
          requiredCount: 1,
          passedCount: 9,
          qualified: false,
        ),
      ),
    ], view: FeatureQueryView.bykcStatistics);
    expect(find.text('有效次数'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('课程小类'), findsOneWidget);
    expect(find.text('9 / 1'), findsOneWidget);
    expect(find.text('未达标'), findsOneWidget);
    expect(find.text('达标'), findsNothing);
  });
}

Future<void> _open(
  WidgetTester tester,
  List<FeatureDetail> details, {
  FeatureQueryView view = FeatureQueryView.summary,
  List<FeatureQuery>? queries,
  UiError? statisticsError,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  var currentQuery = FeatureQuery(view: view);
  var revision = 1;
  await tester.pumpWidget(
    MaterialApp(
      home: StatefulBuilder(
        builder: (context, update) => coordinatedShell(
          initialDestination: UiDestination.study,
          user: const UserSummary(username: 'synthetic'),
          snapshots: {
            for (final id in FeatureId.values)
              id: FeatureSnapshot(
                feature: id,
                status:
                    id == FeatureId.bykc &&
                        currentQuery.view == FeatureQueryView.bykcStatistics &&
                        statisticsError != null
                    ? FeatureLoadStatus.failure
                    : FeatureLoadStatus.success,
                error:
                    id == FeatureId.bykc &&
                        currentQuery.view == FeatureQueryView.bykcStatistics
                    ? statisticsError
                    : null,
                details: id != FeatureId.bykc
                    ? const []
                    : [
                        for (final detail in details)
                          if (currentQuery.view ==
                                  FeatureQueryView.bykcChosenCourses &&
                              currentQuery.courseId != null &&
                              detail.presentation is BykcChosenPresentation)
                            FeatureDetail(
                              title: detail.title,
                              fields: detail.fields,
                              actions: detail.actions,
                              presentation:
                                  (detail.presentation!
                                          as BykcChosenPresentation)
                                      .withFullDetail(
                                        BykcCoursePresentation(
                                          id: int.parse(currentQuery.courseId!),
                                          courseName: detail.title,
                                          status: BykcCourseStatus.selected,
                                          selected: true,
                                          isDetail: true,
                                          supplement:
                                              const BykcCourseSupplement(),
                                        ),
                                      ),
                            )
                          else
                            detail,
                      ],
                readContext: id == FeatureId.bykc
                    ? FeatureReadContext(
                        query: currentQuery,
                        requestRevision: revision,
                      )
                    : null,
              ),
          },
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onFeatureQuery: (_, q) async {
            queries?.add(q);
            update(() {
              currentQuery = q;
              revision++;
            });
          },
          onBykcCourseAction: (_, __) async => throw StateError('本用例禁止写入'),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (view == FeatureQueryView.summary) {
    await openFeature(tester, FeatureId.bykc);
  } else {
    await tester.tap(find.widgetWithText(Card, FeatureId.bykc.title));
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(view == FeatureQueryView.bykcStatistics ? '统计' : '已选'),
    );
    await tester.pumpAndSettle();
  }
}
