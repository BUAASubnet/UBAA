import 'package:ubaa_ui/ubaa_ui.dart' show UiDestination;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart' show mapCoreErrorJson;
import 'package:ubaa_ui/src/features/bykc/detail_list.dart';
import 'package:ubaa_ui/src/common/paged_results.dart';
import '../../support/navigation.dart';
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

  testWidgets('博雅列表选课时间沿旧版按当前时间显示开始或截止，不由状态猜测', (tester) async {
    await _open(tester, const [
      FeatureDetail(
        title: '合成未来课程',
        presentation: BykcCoursePresentation(
          id: 1,
          courseName: '合成未来课程',
          status: BykcCourseStatus.available,
          courseSelectStartDate: '2100-01-01 08:00:00',
          courseSelectEndDate: '2100-01-02 18:00:00',
        ),
      ),
      FeatureDetail(
        title: '合成已开始课程',
        presentation: BykcCoursePresentation(
          id: 2,
          courseName: '合成已开始课程',
          status: BykcCourseStatus.preview,
          courseSelectStartDate: '2000-01-01 08:00:00',
          courseSelectEndDate: '2000-01-02 18:00:00',
        ),
      ),
    ]);
    expect(find.textContaining('开始选课'), findsOneWidget);
    expect(find.textContaining('截止选课'), findsOneWidget);
    expect(find.textContaining('2100年1月1日 08:00'), findsOneWidget);
    expect(find.textContaining('2000年1月2日 18:00'), findsOneWidget);
    expect(find.textContaining('2100-01-02'), findsNothing);
    expect(find.textContaining('2000-01-01'), findsNothing);
  });
  testWidgets('已选博雅沿旧版连续滚动，不插入每20条的本地分页', (tester) async {
    await _open(tester, [
      for (var i = 1; i <= 25; i++)
        FeatureDetail(
          title: '合成已选课 $i',
          presentation: BykcChosenPresentation(
            recordId: 9000 + i,
            courseId: i,
            courseName: '合成已选课 $i',
          ),
        ),
    ], view: FeatureQueryView.bykcChosenCourses);
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '详情分页',
      ),
      findsNothing,
    );
    await tester.scrollUntilVisible(
      find.widgetWithText(Card, '合成已选课 25'),
      250,
      scrollable: find.byType(Scrollable).hitTestable().last,
      maxScrolls: 40,
    );
    expect(find.widgetWithText(Card, '合成已选课 25'), findsOneWidget);
  });
  testWidgets('博雅旧版状态筛选只在面板中出现，关闭重开保留且不误发请求', (tester) async {
    final queries = <FeatureQuery>[];
    await _open(tester, const [
      FeatureDetail(
        title: '合成可选课',
        presentation: BykcCoursePresentation(
          id: 1,
          courseName: '合成可选课',
          status: BykcCourseStatus.available,
        ),
      ),
      FeatureDetail(
        title: '合成过期课',
        presentation: BykcCoursePresentation(
          id: 2,
          courseName: '合成过期课',
          status: BykcCourseStatus.expired,
        ),
      ),
    ], queries: queries);
    expect(find.text('合成过期课'), findsNothing);
    expect(find.byType(FilterChip), findsNothing);
    await openQueryPanel(tester);
    await tester.tap(find.widgetWithText(FilterChip, '已过期'));
    await closeQueryPanel(tester);
    expect(find.text('合成过期课'), findsOneWidget);
    await openQueryPanel(tester);
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '已过期'))
          .selected,
      isTrue,
    );
    expect(queries, isEmpty);
  });
  testWidgets('博雅课程列表保留服务端返回顺序', (tester) async {
    FeatureDetail course(int id, String name, String start) => FeatureDetail(
      title: name,
      presentation: BykcCoursePresentation(
        id: id,
        courseName: name,
        status: BykcCourseStatus.available,
        courseStartDate: start,
      ),
    );
    await _open(tester, [
      course(1, '较晚博雅', '2026-11-25 18:00:00'),
      course(2, '较早博雅', '2026-11-20 18:00:00'),
      course(3, '中间博雅', '2026-11-22 18:00:00'),
    ]);
    final order = [
      '较晚博雅',
      '较早博雅',
      '中间博雅',
    ].map((name) => tester.getTopLeft(find.text(name)).dy).toList();
    expect(order, [...order]..sort());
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
  testWidgets('直连博雅统计受校园网限制时保留切换提示和重试', (tester) async {
    final error = mapCoreErrorJson({
      'code': 'network_error',
      'kind': 'network',
      'retryable': false,
      'resolvedRoute': 'direct',
      'diagnostic':
          '{"source":"crates/ubaa_core/src/error/mod.rs:140","stage":"network","reason":"campus_network_required"}',
    });
    final queries = <FeatureQuery>[];
    await _open(
      tester,
      const [],
      view: FeatureQueryView.bykcStatistics,
      queries: queries,
      statisticsError: error,
    );

    expect(error.retryable, isFalse);
    expect(find.text('请切换到 WebVPN 后重试'), findsOneWidget);
    queries.clear();
    await tester.tap(find.widgetWithText(FilledButton, '重试'));
    await tester.pumpAndSettle();
    expect(queries.single.view, FeatureQueryView.bykcStatistics);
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
  testWidgets('博雅已选课程卡显示考勤考核，低频配置进入详情', (tester) async {
    await _open(tester, const [
      FeatureDetail(
        title: '合成已选课',
        presentation: BykcChosenPresentation(
          recordId: 9001,
          courseId: 7,
          courseName: '合成已选课',
          checkin: 5,
          pass: null,
          score: 0,
          signPointCount: 1,
          courseSignType: 3,
        ),
        fields: [FeatureField(label: '课程 ID', value: '999')],
        actions: [
          BykcDeselectAction(
            courseId: 7,
            eligibility: ActionEligibility.allowed,
          ),
        ],
      ),
    ], view: FeatureQueryView.bykcChosenCourses);
    expect(find.textContaining('已上课、未下课'), findsOneWidget);
    expect(find.textContaining('待考核'), findsOneWidget);
    expect(find.textContaining('0 分'), findsOneWidget);
    expect(find.text('退选'), findsOneWidget);
    await tester.tap(find.widgetWithText(Card, '合成已选课'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '课程详情'), findsOneWidget);
    expect(find.text('上课信息'), findsOneWidget);
    expect(find.text('退选'), findsOneWidget);
    expect(find.text('999'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, '合成已选课'), findsOneWidget);
    expect(find.text('退选'), findsOneWidget);
  });

  testWidgets('博雅课程名额进度条不向无障碍朗读暴露', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await _open(tester, const [
        FeatureDetail(
          title: '带进度条博雅课',
          presentation: BykcCoursePresentation(
            id: 88,
            status: BykcCourseStatus.available,
            courseName: '带进度条博雅课',
            courseCurrentCount: 12,
            courseMaxCount: 30,
          ),
        ),
      ]);
      final indicator = find.byType(LinearProgressIndicator);
      expect(indicator, findsOneWidget);
      expect(
        find.ancestor(
          of: indicator,
          matching: find.byWidgetPredicate(
            (w) => w is ExcludeSemantics && w.excluding,
          ),
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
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
          routePolicy: RoutePolicy.direct,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onFeatureQuery: (_, q) async {
            queries?.add(q);
            update(() {
              currentQuery = q;
              revision++;
            });
          },
          onPrepareBykcWrite: (_, __) async => throw StateError('本用例禁止准备写入'),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
          onRoutePolicyChanged: (_) {},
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
