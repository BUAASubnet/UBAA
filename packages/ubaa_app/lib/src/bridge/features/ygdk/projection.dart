import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ActionEligibility,
        YgdkItem,
        YgdkOverview,
        YgdkRecord,
        YgdkRecordsPage,
        YgdkTermSummary;
import 'package:ubaa_app/domain.dart' hide YgdkOverview;
import 'package:ubaa_app/domain.dart' as domain show YgdkOverview;
import '../../support/mapping.dart'
    show bridgeCompactFields, bridgeCountResult, bridgeField, bridgePagination;

FeatureResult bridgeMapYgdkOverviewResult(
  YgdkOverview data,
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
  YgdkOverview data,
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
  YgdkTermSummary counts,
  ConnectionMode resolvedRoute, {
  required int classifyId,
  required String classifyName,
  required int defaultItemId,
  required String defaultItemName,
  required List<FeatureDetail> details,
}) {
  final termCount = counts.termCount;
  final termTarget = counts.termTarget;
  final summary = termTarget == null
      ? '已打卡 $termCount 次'
      : '学期进度 $termCount/$termTarget';
  return FeatureResult.success(
    summary: summary,
    overview: domain.YgdkOverview(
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
  YgdkRecordsPage data,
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
            bridgeField('图片数量', '${item.images.length}'),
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
  YgdkOverview overview,
  YgdkItem item,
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
  if (item.submitEligibility != ActionEligibility.allowed ||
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
      eligibility: item.submitEligibility,
    ),
  ];
}

YgdkRecordPresentation _ygdkRecordPresentation(YgdkRecord item) =>
    YgdkRecordPresentation(
      recordId: item.recordId,
      itemId: item.itemId,
      itemName: item.itemName,
      startTime: item.startTime,
      endTime: item.endTime,
      place: item.place,
      imageCount: item.images.length,
      isOpen: item.isOpen,
      state: item.state,
      createdAt: item.createdAt,
      createdAtLabel: item.createdAtLabel,
    );
