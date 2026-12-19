part of 'projection.dart';

String _hangzhouOrderStatusText(int? orderStatus, int? checkStatus) {
  if ((checkStatus ?? 0) < 0) {
    return _cgyyCheckStatusText(checkStatus) ?? '审批驳回';
  }
  return switch (orderStatus) {
    2 => '已取消',
    1 when checkStatus == 1 => '审批通过',
    1 when (checkStatus ?? 0) > 0 => '待审批',
    3 => '占用',
    1 => '正常',
    final value => value == null ? '未知' : '未知($value)',
  };
}

/// 杭州订单的取消入口只排除明确已取消或已结束的订单；能否取消最终由
/// 场馆系统的取消提醒与取消接口决定，界面不推断杭州的取消时限。
List<FeatureAction> _hangzhouCancelActions(BridgeCgyyOrder item, DateTime now) {
  final end = DateTime.tryParse(
    (item.reservationEndDate ?? '').trim().replaceFirst(' ', 'T'),
  );
  final cancelled = item.orderStatus == 2 || (item.checkStatus ?? 0) < 0;
  final action = HangzhouCgyyCancelAction(
    orderId: item.id,
    eligibility: cancelled || (end != null && !now.isBefore(end))
        ? ActionEligibility.denied
        : ActionEligibility.allowed,
  );
  return action.isUsable ? <FeatureAction>[action] : const <FeatureAction>[];
}

/// 杭州校区我的预约列表：不提供详情跳转；可取消的订单附带取消能力。
FeatureResult bridgeMapHangzhouCgyyOrdersResult(
  BridgeCgyyOrdersPage data,
  ConnectionMode resolvedRoute,
) {
  final now = DateTime.now();
  final details = data.content
      .map(
        (item) => FeatureDetail(
          title: item.theme ?? item.siteName ?? '杭州预约 ${item.id}',
          subtitle: item.venueSpaceName ?? item.venueName,
          presentation: _cgyyOrderPresentation(
            item,
            statusText: _hangzhouOrderStatusText(
              item.orderStatus,
              item.checkStatus,
            ),
          ),
          actions: _hangzhouCancelActions(item, now),
          fields: bridgeCompactFields(<FeatureField?>[
            bridgeField('场馆', item.venueName),
            bridgeField(
              '日期',
              item.reservationDateDetail ?? item.reservationDate,
            ),
            bridgeField('开始', item.reservationStartDate),
            bridgeField('结束', item.reservationEndDate),
            bridgeField('用途', item.purposeTypeName),
            bridgeField(
              '订单状态',
              _hangzhouOrderStatusText(item.orderStatus, item.checkStatus),
            ),
            bridgeField('审核状态', _cgyyCheckStatusText(item.checkStatus)),
          ]),
        ),
      )
      .toList(growable: false);
  return bridgeCountResult(
    data.content.length,
    '条杭州预约',
    details: details,
    pagination: bridgePagination(
      page: data.number + 1,
      size: data.size,
      total: data.totalElements,
      totalPages: data.totalPages,
    ),
    resolvedRoute: resolvedRoute,
  );
}
