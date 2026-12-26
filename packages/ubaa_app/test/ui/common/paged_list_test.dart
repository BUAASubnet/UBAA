import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/common/paged_list.dart';

final class _Record {
  const _Record(this.id, this.label);
  final int id;
  final String label;
}

DataEvidence _evidence({
  String accountId = 'acc-1',
  DataOrigin origin = DataOrigin.online,
  bool complete = true,
}) => DataEvidence(
  accountId: accountId,
  origin: origin,
  fetchedAt: DateTime(2026, 4, 1, 10),
  complete: complete,
  savedForOffline: origin == DataOrigin.persisted,
);

void main() {
  group('PagedList', () {
    test('多页合并按 key 去重并更新重复项，正确维护 canLoadNext 与 PagingState', () {
      final list = PagedList<_Record>(keyOf: (item) => item.id);

      list.acceptPage(
        const [_Record(1, 'A-v1'), _Record(2, 'B')],
        pagination: const PageInfo(page: 1, size: 2, total: 4),
        evidence: _evidence(),
      );
      expect(list.items.map((e) => '${e.id}:${e.label}'), ['1:A-v1', '2:B']);
      expect(list.lastLoadedPage, 1);
      expect(list.canLoadNext, isTrue);
      expect(
        list.pagingState,
        const PagingState(generation: 0, loading: false, hasMore: true),
      );

      expect(list.beginNextPage(), 2);
      expect(list.pagingState.loading, isTrue);

      // 第二页包含已存在键 1（应就地更新）与新键 3。
      list.acceptPage(
        const [_Record(1, 'A-v2'), _Record(3, 'C')],
        pagination: const PageInfo(page: 2, size: 2, total: 3, hasMore: false),
        evidence: _evidence(),
      );
      expect(list.items.map((e) => '${e.id}:${e.label}'), [
        '1:A-v2',
        '2:B',
        '3:C',
      ]);
      expect(list.lastLoadedPage, 2);
      expect(list.canLoadNext, isFalse);
      expect(list.beginNextPage(), isNull);
      expect(
        list.pagingState,
        const PagingState(generation: 0, loading: false, hasMore: false),
      );
    });

    test('支持 0 起始页码（如 CgyyOrders）并正确映射请求页码', () {
      final list = PagedList<_Record>(keyOf: (item) => item.id, firstPage: 0);

      list.acceptPage(
        const [_Record(10, 'Order 1')],
        pagination: const PageInfo(page: 1, size: 1, total: 3),
        evidence: _evidence(),
      );
      expect(list.requestPageFor(1), 0);
      expect(list.beginNextPage(), 1);

      list.acceptPage(
        const [_Record(11, 'Order 2')],
        pagination: const PageInfo(page: 2, size: 1, total: 3),
        evidence: _evidence(),
      );
      expect(list.beginNextPage(), 2);
    });

    test('首页刷新重置旧列表，账号切换重置防止跨账号混合', () {
      final list = PagedList<_Record>(keyOf: (item) => item.id);

      list.acceptPage(
        const [_Record(1, 'A'), _Record(2, 'B')],
        pagination: const PageInfo(page: 1, size: 2, total: 4),
        evidence: _evidence(accountId: 'acc-1'),
      );
      expect(list.beginNextPage(), 2);
      list.acceptPage(
        const [_Record(3, 'C')],
        pagination: const PageInfo(page: 2, size: 2, total: 4),
        evidence: _evidence(accountId: 'acc-1'),
      );
      expect(list.items.length, 3);

      // 首页刷新清空续页并替换为新首页。
      list.acceptPage(
        const [_Record(1, 'A-fresh')],
        pagination: const PageInfo(page: 1, size: 2, total: 2),
        evidence: _evidence(accountId: 'acc-1'),
      );
      expect(list.items.map((e) => '${e.id}:${e.label}'), ['1:A-fresh']);
      expect(list.lastLoadedPage, 1);
      expect(list.canLoadNext, isFalse);

      // 续载期间若收到其他账号响应，必须清空并报错。
      list.acceptPage(
        const [_Record(1, 'A-1')],
        pagination: const PageInfo(page: 1, size: 1, total: 2),
        evidence: _evidence(accountId: 'acc-1'),
      );
      expect(list.beginNextPage(), 2);
      list.acceptPage(
        const [_Record(9, 'Other')],
        pagination: const PageInfo(page: 2, size: 1, total: 2),
        evidence: _evidence(accountId: 'acc-2'),
      );
      expect(list.items, isEmpty);
      expect(list.error, isNotNull);

      // 切换账号后正常收到新账号首页，干净替换。
      list.acceptPage(
        const [_Record(1, 'A-1')],
        pagination: const PageInfo(page: 1, size: 1, total: 2),
        evidence: _evidence(accountId: 'acc-1'),
      );
      list.acceptPage(
        const [_Record(99, 'B-1')],
        pagination: const PageInfo(page: 1, size: 1, total: 1),
        evidence: _evidence(accountId: 'acc-2'),
      );
      expect(list.items.map((e) => e.id), [99]);
      expect(list.error, isNull);
    });

    test('缓存失效恢复重放期间保留原列表，全部重放完成后原子替换', () {
      final list = PagedList<_Record>(keyOf: (item) => item.id);

      list.acceptPage(
        const [_Record(1, 'old-1')],
        pagination: const PageInfo(page: 1, size: 1, total: 3),
        evidence: _evidence(),
      );
      expect(list.beginNextPage(), 2);
      list.acceptPage(
        const [_Record(2, 'old-2')],
        pagination: const PageInfo(page: 2, size: 1, total: 3),
        evidence: _evidence(),
      );

      // 触发失效恢复：原列表保留，generation 递增，canLoadNext 暂停，等待从首页重放至第 2 页。
      list.beginRecovery();
      expect(list.isRecovering, isTrue);
      expect(list.generation, 1);
      expect(list.canLoadNext, isFalse);
      expect(list.items.map((e) => e.label), ['old-1', 'old-2']);
      expect(list.nextRecoveryRequestPage, 1);

      expect(list.beginNextPage(), 1);
      list.acceptPage(
        const [_Record(1, 'new-1')],
        pagination: const PageInfo(page: 1, size: 1, total: 3),
        evidence: _evidence(),
      );
      // 尚未重放完第 2 页，展示列表仍保持原样。
      expect(list.isRecovering, isTrue);
      expect(list.items.map((e) => e.label), ['old-1', 'old-2']);
      expect(list.nextRecoveryRequestPage, 2);

      expect(list.beginNextPage(), 2);
      list.acceptPage(
        const [_Record(2, 'new-2')],
        pagination: const PageInfo(page: 2, size: 1, total: 3),
        evidence: _evidence(),
      );
      // 重放完成，原子替换并恢复续载能力。
      expect(list.isRecovering, isFalse);
      expect(list.items.map((e) => e.label), ['new-1', 'new-2']);
      expect(list.canLoadNext, isTrue);
      expect(list.error, isNull);
    });

    test('持久化缓存结果不开放续载，acceptResult 便捷方法正确解包 ReadResult', () {
      final list = PagedList<_Record>(keyOf: (item) => item.id);

      list.acceptResult<List<_Record>>(
        ReadResult<List<_Record>>(
          data: const [_Record(1, 'cached')],
          pagination: const PageInfo(page: 1, size: 1, total: 5),
          evidence: _evidence(origin: DataOrigin.persisted),
        ),
        (data) => data,
      );
      expect(list.items.length, 1);
      expect(list.canLoadNext, isFalse);
      expect(list.pagingState.hasMore, isFalse);
    });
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

  test('续载被打断或收到重复页时保留列表并允许重试原页', () {
    final list = PagedList<int>(keyOf: (id) => id, firstPage: 0);
    const first = PageInfo(page: 1, size: 2, total: 6);
    list.acceptPage([1, 2], pagination: first);
    expect(list.beginNextPage(), 1);
    list.abandon();
    expect(list.isLoading, isFalse);
    expect(list.error, isNull);
    expect(list.items, [1, 2]);
    expect(list.beginNextPage(), 1);
    list.acceptPage([1, 2], pagination: first);
    expect(list.error, isNotNull);
    expect(list.items, [1, 2]);
    expect(list.beginNextPage(), 1);
    list.acceptPage([
      3,
      4,
    ], pagination: const PageInfo(page: 2, size: 2, total: 6));
    expect(list.items, [1, 2, 3, 4]);
    list.beginRecovery();
    expect(list.beginNextPage(), 0);
    list.acceptPage([11, 12], pagination: first);
    expect(list.beginNextPage(), 1);
    list.acceptPage([11, 12], pagination: first);
    expect(list.items, [1, 2, 3, 4]);
    expect(list.error, isNotNull);
    expect(list.nextRecoveryRequestPage, isNull);
    expect(list.beginNextPage(), 0);
    list.acceptPage([11, 12], pagination: first);
    expect(list.beginNextPage(), 1);
    list.acceptPage([]);
    expect(list.items, [11, 12]);
    expect(list.lastLoadedPage, 1);
    expect(list.canLoadNext, isFalse);
    expect(list.error, isNull);
  });
}
