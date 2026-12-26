import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/paged_list.dart';
import 'package:ubaa_app/src/ui/common/paged_results.dart';

FeatureSnapshot page(
  int number,
  List<int> ids, {
  ConnectionMode route = ConnectionMode.direct,
}) => FeatureSnapshot(
  feature: FeatureId.cgyy,
  status: FeatureLoadStatus.success,
  resolvedRoute: route,
  pagination: FeaturePagination(page: number, size: 2, total: 6),
  details: [for (final id in ids) FeatureDetail(title: '订单$id')],
);

void main() {
  test('当前分页功能只对各自的列表查询开放续页', () {
    const pagedViews = {
      FeatureId.bykc: FeatureQueryView.summary,
      FeatureId.cgyy: FeatureQueryView.cgyyOrders,
      FeatureId.hangzhouCgyy: FeatureQueryView.cgyyOrders,
      FeatureId.libbook: FeatureQueryView.libbookBookings,
      FeatureId.ygdk: FeatureQueryView.ygdkRecords,
    };
    for (final feature in FeatureId.values) {
      final supported = FeatureQueryView.values.where(
        (view) => PagedResults.supports(feature, FeatureQuery(view: view)),
      );
      expect(
        supported,
        pagedViews.containsKey(feature) ? [pagedViews[feature]] : isEmpty,
        reason: feature.name,
      );
      expect(PagedResults.supports(feature, null), feature == FeatureId.bykc);
    }
  });

  for (final ids in [
    <int>[],
    [1, 2],
  ]) {
    test('博雅空页或没有新增课程时终止重复续载，重置刷新可重新发现课程：$ids', () {
      final paged = PagedList<BykcCourseCatalogItem>(
        keyOf: (item) => item.course.id,
        firstPage: 1,
      );
      List<BykcCourseCatalogItem> items(List<int> values) => [
        for (final id in values)
          BykcCourseCatalogItem(
            course: BykcCourse(
              id: id,
              courseName: '课程$id',
              status: BykcCourseStatus.available,
              selectEligibility: ActionEligibility.unknown,
              deselectEligibility: ActionEligibility.unknown,
            ),
            audienceCampuses: const <String>[],
            hasSignPoints: false,
          ),
      ];
      paged.acceptPage(
        items([1, 2]),
        pagination: const PageInfo(page: 1, size: 2, total: 20),
      );
      expect(paged.beginNextPage(), 2);
      paged.acceptPage(
        items(ids),
        pagination: const PageInfo(page: 2, size: 2, total: 20),
      );
      expect(paged.items.map((i) => i.course.courseName), ['课程1', '课程2']);
      expect(paged.error, isNotNull);
      paged.beginRecovery();
      expect(paged.beginNextPage(), 1);
      paged.acceptPage(
        items([1, 2]),
        pagination: const PageInfo(page: 1, size: 2, total: 20),
      );
      expect(paged.beginNextPage(), 2);
      paged.acceptPage(
        items([3, 4]),
        pagination: const PageInfo(page: 2, size: 2, total: 20),
      );
      expect(paged.items, hasLength(4));
      expect(paged.canLoadNext, isTrue);
    });
  }

  test('写入打断续载时保留前页且下一次仍请求原页', () {
    final feed = PagedResults();
    const query = FeatureQuery(view: FeatureQueryView.cgyyOrders);
    final first = page(1, [1, 2]);
    feed.accept(first, query);
    final next = feed.begin(first, query)!;
    feed.abandon();
    expect(feed.loading, isFalse);
    expect(feed.error, isNull);
    expect(feed.details.map((d) => d.title), ['订单1', '订单2']);
    expect(feed.begin(first, query)!.page, next.page);
    final merged = feed.accept(page(2, [3, 4]), next);
    expect(merged.details.map((d) => d.title), ['订单1', '订单2', '订单3', '订单4']);
  });

  test('同账号恢复读齐原页数后替换，失败和重复页保留旧列表', () {
    final feed = PagedResults();
    const query = FeatureQuery(view: FeatureQueryView.cgyyOrders);
    final first = page(1, [1, 2]);
    feed.accept(first, query);
    final second = feed.begin(first, query)!;
    feed.accept(page(2, [3, 4]), second);
    feed.cancelPending();
    feed.accept(page(2, [13, 14]), second);
    expect(feed.recoveryQuery!.page, 0);
    var shown = feed.accept(page(1, [11, 12]), feed.recoveryQuery);
    expect(shown.details.map((d) => d.title), ['订单1', '订单2', '订单3', '订单4']);
    expect(feed.recoveryQuery!.page, 1);
    shown = feed.accept(
      page(2, [13, 14]).copyWith(status: FeatureLoadStatus.failure),
      feed.recoveryQuery,
    );
    expect(shown.details.map((d) => d.title), ['订单1', '订单2', '订单3', '订单4']);
    expect(feed.recoveryQuery, isNull);
    expect(feed.begin(shown, second)!.page, 0);
    feed.accept(page(1, [11, 12]), feed.recoveryQuery);
    shown = feed.accept(page(2, [13, 14]), feed.recoveryQuery);
    expect(shown.details.map((d) => d.title), ['订单11', '订单12', '订单13', '订单14']);
    expect(feed.error, isNull);
    feed.cancelPending();
    feed.accept(page(2, [13, 14]), second);
    feed.accept(page(1, [11, 12]), feed.recoveryQuery);
    shown = feed.accept(page(1, [11, 12]), feed.recoveryQuery);
    expect(shown.details, hasLength(4));
    expect(feed.recoveryQuery, isNull);
    expect(feed.error, isNotNull);
  });

  test('零基请求续载去重，失败保留前页且重试原页', () {
    final paged = PagedList<int>(keyOf: (id) => id, firstPage: 0);
    paged.acceptPage(const [
      1,
      2,
    ], pagination: const PageInfo(page: 1, size: 2, total: 6));
    expect(paged.beginNextPage(), 1);
    expect(paged.beginNextPage(), isNull);
    paged.fail();
    expect(paged.items, const [1, 2]);
    expect(paged.beginNextPage(), 1);
    paged.acceptPage(const [
      2,
      3,
    ], pagination: const PageInfo(page: 2, size: 2, total: 6));
    expect(paged.items, const [1, 2, 3]);
    expect(paged.error, isNull);
    expect(paged.pageInfo!.total, 6);
    expect(paged.pageInfo!.page, 2);
  });

  test('缺页码的空续页符合零基来件查询时，发布已复核的首页', () {
    final feed = PagedResults();
    const query = FeatureQuery(view: FeatureQueryView.cgyyOrders);
    final first = page(1, [1, 2]);
    feed.accept(first, query);
    final second = feed.begin(first, query)!;
    feed.accept(page(2, [3, 4]), second);

    feed.cancelPending();
    feed.accept(page(2, [13, 14]), second);
    feed.accept(page(1, [11, 12]), feed.recoveryQuery);
    expect(feed.recoveryQuery!.page, 1);
    final shown = feed.accept(
      FeatureSnapshot(
        feature: FeatureId.cgyy,
        status: FeatureLoadStatus.empty,
        readContext: FeatureReadContext(query: second, requestRevision: 4),
      ),
      second,
    );
    expect(shown.details.map((detail) => detail.title), ['订单11', '订单12']);
    expect(shown.pagination?.page, 1);
    expect(feed.hasMore, isFalse);
    expect(feed.error, isNull);
  });

  test('重复页不能并入原列表', () {
    final feed = PagedResults();
    const query = FeatureQuery(view: FeatureQueryView.cgyyOrders);
    final first = page(1, [1, 2]);
    feed.accept(first, query);
    final next = feed.begin(first, query)!;
    final merged = feed.accept(page(1, [1, 2]), next);
    expect(merged.details.length, 2);
    expect(feed.error, isNotNull);
  });
}
