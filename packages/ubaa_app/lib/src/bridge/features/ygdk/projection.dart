import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/mapping.dart'
    show
        bridgeActionEligibility,
        bridgeCompactFields,
        bridgeCountResult,
        bridgeField,
        bridgePagination;

FeatureResult bridgeMapYgdkOverviewResult(
  BridgeYgdkOverview data,
  ConnectionMode resolvedRoute,
) {
  final itemIdCounts = <int, int>{};
  for (final item in data.items) {
    itemIdCounts.update(item.itemId, (count) => count + 1, ifAbsent: () => 1);
  }
  return _ygdkOverview(
    data.summary,
    resolvedRoute,
    classifyId: data.classifyId,
    classifyName: data.classifyName,
    defaultItemId: data.defaultItemId,
    defaultItemName: data.defaultItemName,
    details: [
      for (final item in data.items)
        _ygdkItem(
          YgdkItemPresentation(
            itemId: item.itemId,
            name: item.name,
            kind: item.kind,
            sort: item.sort,
          ),
          actions: _ygdkSubmitActions(data, item, itemIdCounts),
        ),
    ],
  );
}

FeatureResult bridgeMapCachedYgdkOverview(
  BridgeCachedYgdkOverview data,
  ConnectionMode route,
) => _ygdkOverview(
  data.summary,
  route,
  classifyId: data.classifyId,
  classifyName: data.classifyName,
  defaultItemId: data.defaultItemId,
  defaultItemName: data.defaultItemName,
  details: [
    for (final item in data.items)
      _ygdkItem(
        YgdkItemPresentation(
          itemId: item.itemId,
          name: item.name,
          kind: item.kind,
          sort: item.sort,
        ),
      ),
  ],
);

FeatureDetail _ygdkItem(
  YgdkItemPresentation item, {
  List<FeatureAction> actions = const [],
}) => FeatureDetail(
  title: item.name,
  presentation: item,
  fields: bridgeCompactFields([
    bridgeField('项目编号', '${item.itemId}'),
    if (item.kind != null) bridgeField('类型', '${item.kind}'),
  ]),
  actions: actions,
);

FeatureResult _ygdkOverview(
  BridgeYgdkTermSummary counts,
  ConnectionMode resolvedRoute, {
  required int classifyId,
  required String classifyName,
  required int defaultItemId,
  required String defaultItemName,
  required List<FeatureDetail> details,
}) {
  final termCount = counts.termCount;
  final termTarget = counts.termTarget;
  final summary = switch ((termCount, termTarget)) {
    (null, _) => '学期次数未知',
    (final count?, null) => '已打卡 $count 次',
    (final count?, final target?) => '学期进度 $count/$target',
  };
  return FeatureResult.success(
    summary: summary,
    overview: YgdkOverview(
      termId: counts.termId,
      termName: counts.termName,
      termCount: counts.termCount,
      termTarget: counts.termTarget,
      weekCount: counts.weekCount,
      weekTarget: counts.weekTarget,
      monthCount: counts.monthCount,
      monthTarget: counts.monthTarget,
      dayCount: counts.dayCount,
      goodCount: counts.goodCount,
      classifyId: classifyId,
      classifyName: classifyName,
      defaultItemId: defaultItemId,
      defaultItemName: defaultItemName,
    ),
    details: details,
    resolvedRoute: resolvedRoute,
  );
}

FeatureResult bridgeMapYgdkRecordsResult(
  BridgeYgdkRecordsPage data,
  ConnectionMode resolvedRoute,
) {
  final details = data.content
      .map(
        (item) => FeatureDetail(
          title: item.itemName ?? '打卡记录 ${item.recordId}',
          subtitle: item.createdAtLabel ?? item.createdAt,
          presentation: _ygdkRecordPresentation(item),
          fields: bridgeCompactFields(<FeatureField?>[
            bridgeField('记录编号', '${item.recordId}'),
            bridgeField('开始时间', item.startTime),
            bridgeField('结束时间', item.endTime),
            bridgeField('地点', item.place),
            bridgeField('公开状态', item.isOpen ? '公开' : '不公开'),
            bridgeField('图片数量', '${item.imageCount}'),
          ]),
        ),
      )
      .toList(growable: false);
  return bridgeCountResult(
    data.content.length,
    '条打卡记录',
    details: details,
    pagination: bridgePagination(
      page: data.page,
      size: data.size,
      total: data.total,
      hasMore: data.hasMore,
    ),
    resolvedRoute: resolvedRoute,
  );
}

List<FeatureAction> _ygdkSubmitActions(
  BridgeYgdkOverview overview,
  BridgeYgdkItem item,
  Map<int, int> itemIdCounts,
) {
  if (overview.classifyId <= 0 ||
      overview.classifyName.trim().isEmpty ||
      item.itemId <= 0 ||
      item.name.trim().isEmpty ||
      itemIdCounts[item.itemId] != 1) {
    return const <FeatureAction>[];
  }
  final target = item.submitTarget;
  if (item.submitEligibility != BridgeActionEligibility.allowed ||
      target == null ||
      target.classifyId != overview.classifyId ||
      target.itemId != item.itemId ||
      target.classifyId <= 0 ||
      target.itemId <= 0) {
    return const <FeatureAction>[];
  }
  return <FeatureAction>[
    YgdkSubmitAction(
      classifyId: target.classifyId,
      itemId: target.itemId,
      eligibility: bridgeActionEligibility(item.submitEligibility),
    ),
  ];
}

YgdkRecordPresentation _ygdkRecordPresentation(BridgeYgdkRecord item) =>
    YgdkRecordPresentation(
      recordId: item.recordId,
      itemId: item.itemId,
      itemName: item.itemName,
      startTime: item.startTime,
      endTime: item.endTime,
      place: item.place,
      imageCount: item.imageCount,
      isOpen: item.isOpen,
      state: item.state,
      createdAt: item.createdAt,
      createdAtLabel: item.createdAtLabel,
    );
