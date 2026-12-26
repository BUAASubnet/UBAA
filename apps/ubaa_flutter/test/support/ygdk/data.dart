import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

FakeBridgeAdapter createSportsAdapter({
  String state = 'normal',
  List<FeatureQuery>? queries,
}) => featureAdapter(
  read: (_, _) =>
      const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
  readYgdkOverview: () => _sportsOverview(state),
  readYgdkRecords: (key) {
    queries?.add(
      FeatureQuery(
        view: FeatureQueryView.ygdkRecords,
        siteId: key.classifyId,
        page: key.page,
        size: key.size,
      ),
    );
    return _sportsRecords(key, state);
  },
  configure: (client) {
    client.onYgdkSubmit = (_) async => throw StateError('只读测试不允许提交阳光打卡');
  },
);

ReadResult<YgdkOverview> _sportsOverview(String state) {
  final long = state == 'long'
      ? List.filled(3, '与校园运动生活及合成体育项目的较长名称').join(' ')
      : '';
  return ReadResult<YgdkOverview>(
    resolvedRoute: ConnectionMode.direct,
    data: YgdkOverview(
      complete: true,
      retainedCounts: false,
      summary: YgdkTermSummary(
        termId: 11,
        termName: '合成学期',
        termCount: 0,
        termCountUnobserved: false,
        termTarget: state == 'empty' ? null : 16,
        weekCount: 0,
        weekTarget: 3,
        monthCount: null,
        monthTarget: 6,
        dayCount: 0,
        goodCount: 2,
      ),
      classifyId: 31,
      classifyName: '合成体育',
      defaultItemId: 7,
      defaultItemName: '合成跑步',
      items: [
        for (var i = 0; i < 3; i++)
          YgdkItem(
            itemId: 7 + i,
            name: '合成运动项目 ${i + 1}$long',
            submitEligibility: i == 2
                ? ActionEligibility.denied
                : ActionEligibility.allowed,
            submitTarget: i == 2
                ? null
                : YgdkSubmitTarget(classifyId: 31, itemId: 7 + i),
          ),
      ],
    ),
  );
}

ReadResult<YgdkRecordsPage> _sportsRecords(YgdkRecordsKey key, String state) {
  final page = key.page <= 0 ? 1 : key.page;
  final size = key.size.clamp(1, 100);
  final total = state == 'empty'
      ? 0
      : state == 'many'
      ? 42
      : 3;
  final long = state == 'long'
      ? List.filled(3, '与校园运动生活及合成体育项目的较长名称').join(' ')
      : '';
  final all = [
    for (var i = 1; i <= total; i++)
      YgdkRecord(
        recordId: i,
        itemId: 7,
        itemName: '合成运动记录 $i$long',
        startTime: '2026-09-09 08:00',
        endTime: '2026-09-09 09:00',
        place: '合成操场$long',
        images: i == 1 ? const <String>['a.png', 'b.png'] : const <String>[],
        isOpen: i == 2,
        state: i == 3 ? 999 : null,
        createdAtLabel: '合成提交时间',
      ),
  ];
  final rows = all.skip((page - 1) * size).take(size).toList();
  final hasMore = page * size < total;
  return ReadResult<YgdkRecordsPage>(
    resolvedRoute: ConnectionMode.direct,
    pagination: PageInfo(
      page: page,
      size: size,
      total: total,
      hasMore: hasMore,
    ),
    data: YgdkRecordsPage(
      content: rows,
      total: total,
      page: page,
      size: size,
      hasMore: hasMore,
    ),
  );
}
