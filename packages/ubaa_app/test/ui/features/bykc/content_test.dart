import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/paged_list.dart';
import 'package:ubaa_app/src/ui/features/bykc/catalog_view.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        BykcChosenDetailKey,
        BykcCourseDetailKey,
        BykcCoursesKey,
        BykcStatisticsKey,
        CoreSlotId,
        ResourceStore;
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/home_shell_harness.dart';
import '../../support/write_harness.dart';

void main() {
  testWidgets('退选资格被拒绝时已选列表与详情按钮均不可点击', (tester) async {
    final chosenCourse = const BykcChosenCourse(
      id: 9001,
      courseId: 7,
      courseName: '退选已截止课程',
      courseStartDate: '2999-01-01 08:00:00',
      courseCancelEndDate: '2000-01-01 00:00:00',
      signEligibility: ActionEligibility.denied,
      signOutEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.denied,
    );
    await _open(
      tester,
      view: FeatureQueryView.bykcChosenCourses,
      chosenCourses: [chosenCourse],
    );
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
    BykcCourseCatalogItem course(
      int id,
      String start,
      BykcCourseStatus status,
    ) => BykcCourseCatalogItem(
      course: BykcCourse(
        id: id,
        courseName: '合成课程$id',
        courseStartDate: start,
        status: status,
        selectEligibility: ActionEligibility.unknown,
        deselectEligibility: ActionEligibility.unknown,
      ),
      audienceCampuses: const <String>[],
      hasSignPoints: false,
    );
    final first = [
      course(1, '2026-11-18 19:00:00', BykcCourseStatus.preview),
      course(2, '2026-11-01 19:00:00', BykcCourseStatus.expired),
      course(3, '2026-11-20 19:00:00', BykcCourseStatus.preview),
    ];
    final paged = PagedList<BykcCourseCatalogItem>(
      keyOf: (item) => item.course.id,
      firstPage: 1,
    );
    paged.acceptPage(
      first,
      pagination: const PageInfo(page: 1, size: 3, total: 4, totalPages: 2),
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime(2026, 11, 12),
        complete: true,
        savedForOffline: true,
      ),
    );
    expect(paged.canLoadNext, isFalse);
    paged.acceptPage(
      first,
      pagination: const PageInfo(page: 1, size: 3, total: 4, totalPages: 2),
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.online,
        fetchedAt: DateTime(2026, 11, 12),
        complete: true,
        savedForOffline: false,
      ),
    );
    expect(paged.beginNextPage(), 2);
    paged.acceptPage(
      [course(4, '2026-11-12 19:00:00', BykcCourseStatus.full)],
      pagination: const PageInfo(page: 2, size: 3, total: 4, totalPages: 2),
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.online,
        fetchedAt: DateTime(2026, 11, 12),
        complete: true,
        savedForOffline: false,
      ),
    );

    final store = ResourceStore();
    addTearDown(store.dispose);
    store
        .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
          const BykcCoursesKey(page: 1, size: 20, all: true),
        )
        .seed(
          ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: const PageInfo(
              page: 1,
              size: 20,
              total: 4,
              totalPages: 1,
            ),
            data: BykcCourseCatalogPage(
              complete: true,
              content: paged.items,
              totalElements: 4,
              totalPages: 1,
              size: 20,
              number: 1,
            ),
          ),
          updatedAt: DateTime(2026, 11, 12),
        );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BykcCatalogView(store: store, cacheEpoch: 0)),
      ),
    );
    await tester.pumpAndSettle();
    final positions = [
      1,
      3,
      4,
    ].map((id) => tester.getTopLeft(find.text('合成课程$id')).dy).toList();
    expect(positions, [...positions]..sort());
    expect(find.text('合成课程2'), findsNothing);
    await tester.enterText(searchField, '合成课程');
    await tester.pumpAndSettle();
    final searchedPositions = [
      1,
      3,
      4,
    ].map((id) => tester.getTopLeft(find.text('合成课程$id')).dy).toList();
    expect(searchedPositions, [...searchedPositions]..sort());
    expect(find.text('合成课程2'), findsNothing);
  });

  testWidgets('博雅卡片正文仍进入详情且列表显示选课入口', (tester) async {
    final fetchedDetails = <int>[];
    await _open(
      tester,
      catalogItems: const [
        BykcCourseCatalogItem(
          course: BykcCourse(
            id: 7,
            courseName: '合成博雅课',
            status: BykcCourseStatus.available,
            courseTeacher: '合成教师',
            coursePosition: '合成教室',
            courseStartDate: '2026-09-09 08:00:00',
            courseEndDate: '2026-09-09 10:00:00',
            courseCurrentCount: 1,
            courseMaxCount: 3,
            selectEligibility: ActionEligibility.allowed,
            deselectEligibility: ActionEligibility.denied,
          ),
          audienceCampuses: <String>[],
          hasSignPoints: false,
        ),
      ],
      onFetchDetail: (id) => fetchedDetails.add(id),
    );
    expect(find.text('合成博雅课'), findsOneWidget);
    expect(find.textContaining('合成教室'), findsOneWidget);
    expect(find.textContaining('08:00'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '选课'), findsOneWidget);
    // 列表只常驻搜索框；课程详情经卡片进入，不提供手填课程 ID。
    expect(find.byType(TextField), findsOneWidget);
    expect(searchField, findsOneWidget);
    await tester.tap(find.widgetWithText(Card, '合成博雅课'));
    await tester.pumpAndSettle();
    expect(fetchedDetails, [7]);
  });

  testWidgets('博雅有效次数为零仍显示，分类达标不由前端重算', (tester) async {
    await _open(
      tester,
      view: FeatureQueryView.bykcStatistics,
      statistics: const BykcStatistics(
        totalValidCount: 0,
        categories: <BykcStatistic>[
          BykcStatistic(
            categoryName: '博雅课程',
            subCategoryName: '美育',
            requiredCount: 1,
            passedCount: 9,
            qualified: false,
          ),
        ],
      ),
    );
    expect(find.text('有效次数'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('课程小类'), findsOneWidget);
    expect(find.text('9 / 1'), findsOneWidget);
    expect(find.text('未达标'), findsOneWidget);
    expect(find.text('达标'), findsNothing);
  });
}

Future<void> _open(
  WidgetTester tester, {
  FeatureQueryView view = FeatureQueryView.summary,
  List<BykcCourseCatalogItem> catalogItems = const [],
  List<BykcChosenCourse> chosenCourses = const [],
  BykcStatistics statistics = const BykcStatistics(
    categories: <BykcStatistic>[],
  ),
  ValueChanged<int>? onFetchDetail,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final client = FakeBridgeSessionClient()
    ..onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.bykcChosen) {
        return ReadResult<List<BykcChosenCourse>>(
          resolvedRoute: ConnectionMode.direct,
          data: chosenCourses,
        );
      }
      return null;
    }
    ..onFetchDynamicSlot = (key, _, _) async => switch (key) {
      BykcCoursesKey() => ReadResult<BykcCourseCatalogPage>(
        resolvedRoute: ConnectionMode.direct,
        pagination: PageInfo(
          page: 1,
          size: 20,
          total: catalogItems.length,
          totalPages: 1,
        ),
        data: BykcCourseCatalogPage(
          complete: true,
          content: catalogItems,
          totalElements: catalogItems.length,
          totalPages: 1,
          size: 20,
          number: 1,
        ),
      ),
      BykcCourseDetailKey(:final courseId) => () {
        onFetchDetail?.call(courseId);
        final item = catalogItems
            .where((entry) => entry.course.id == courseId)
            .firstOrNull;
        return ReadResult<BykcCourseFullDetail>(
          resolvedRoute: ConnectionMode.direct,
          data: BykcCourseFullDetail(
            course:
                item ??
                BykcCourseCatalogItem(
                  course: BykcCourse(
                    id: courseId,
                    courseName: '合成详情',
                    status: BykcCourseStatus.available,
                    selectEligibility: ActionEligibility.unknown,
                    deselectEligibility: ActionEligibility.unknown,
                  ),
                  audienceCampuses: const <String>[],
                  hasSignPoints: false,
                ),
            audienceColleges: const <String>[],
            audienceTerms: const <String>[],
            audienceGroups: const <String>[],
          ),
        );
      }(),
      BykcChosenDetailKey(:final courseId) => () {
        final chosen = chosenCourses
            .where((entry) => entry.courseId == courseId)
            .firstOrNull;
        return ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
          resolvedRoute: ConnectionMode.direct,
          data: (
            chosen,
            chosen == null
                ? null
                : BykcCourseFullDetail(
                    course: BykcCourseCatalogItem(
                      course: BykcCourse(
                        id: courseId,
                        courseName: chosen.courseName,
                        status: BykcCourseStatus.selected,
                        selected: true,
                        selectEligibility: ActionEligibility.denied,
                        deselectEligibility: chosen.deselectEligibility,
                      ),
                      audienceCampuses: const <String>[],
                      hasSignPoints: false,
                    ),
                    audienceColleges: const <String>[],
                    audienceTerms: const <String>[],
                    audienceGroups: const <String>[],
                  ),
          ),
        );
      }(),
      BykcStatisticsKey() => ReadResult<BykcStatistics>(
        resolvedRoute: ConnectionMode.direct,
        data: statistics,
      ),
      _ => null,
    };
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: coordinatedShell(
        initialDestination: UiDestination.study,
        user: const UserSummary(username: 'synthetic'),
        store: store,
        snapshots: resolvedHomeSnapshots(),
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onBykcCourseAction: (_, __) async => throw StateError('本用例禁止写入'),
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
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
