import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_keys.dart';
import '../../support/mapping.dart'
    show
        bridgeActionEligibility,
        bridgeCompactFields,
        bridgeCountResult,
        bridgeField,
        bridgePagination;
part 'cache_projection.dart';
part 'cached_models.dart';
part 'day_projection.dart';
part 'hangzhou_projection.dart';

FeatureResult bridgeMapCgyyOrdersResult(
  BridgeCgyyOrdersPage data,
  ConnectionMode route,
) => _orders(
  [
    for (final item in data.content)
      _orderDetail(
        _cgyyOrderRecord(item),
        item.state,
        online: item,
        navigate: true,
      ),
  ],
  route,
  bridgePagination(
    page: data.number + 1,
    size: data.size,
    total: data.totalElements,
    totalPages: data.totalPages,
  ),
);

FeatureResult bridgeMapCgyyOrderDetailResult(
  BridgeCgyyOrder item,
  ConnectionMode route,
) => _orderResult(
  _orderDetail(_cgyyOrderRecord(item), item.state, online: item),
  route,
);

FeatureResult _orders(
  List<FeatureDetail> details,
  ConnectionMode route,
  FeaturePagination? pagination,
) => bridgeCountResult(
  details.length,
  '条研讨室订单',
  details: details,
  pagination: pagination,
  resolvedRoute: route,
);

FeatureResult _orderResult(FeatureDetail detail, ConnectionMode route) =>
    FeatureResult.success(
      summary: '订单详情',
      details: [detail],
      resolvedRoute: route,
    );

FeatureDetail _orderDetail(
  CgyyOrderRecord item,
  BridgeCgyyOrderState state, {
  BridgeCgyyOrder? online,
  bool navigate = false,
}) => FeatureDetail(
  title: item.activity?.theme ?? item.siteName ?? '研讨室订单 ${item.id}',
  subtitle: item.venueSpaceName ?? item.venueName,
  space: item,
  readNavigation: !navigate || item.id <= 0
      ? null
      : FeatureReadNavigation(
          feature: FeatureId.cgyy,
          query: FeatureQuery(
            view: FeatureQueryView.cgyyOrderDetail,
            orderId: item.id,
          ),
        ),
  fields: bridgeCompactFields(<FeatureField?>[
    bridgeField('订单编号', '${item.id}'),
    if (!navigate) bridgeField('校区', item.campusName),
    bridgeField('日期', item.reservationDateDetail ?? item.reservationDate),
    bridgeField('开始', item.reservationStartDate),
    bridgeField('结束', item.reservationEndDate),
    bridgeField('用途', item.activity?.purposeTypeName),
    item.activity?.joinerNum == null
        ? null
        : bridgeField('参与人数', '${item.activity?.joinerNum}'),
    bridgeField('订单状态', item.orderStatus?.toString()),
    bridgeField('审核状态', item.checkStatus?.toString()),
    bridgeField('订单状态说明', item.statusText),
    bridgeField('审核状态说明', item.checkStatusText),
  ]),
  actions: [
    if (item.id > 0)
      CgyyCancelAction(
        orderId: item.id,
        state: CgyyOrderState.values.byName(state.name),
        targetOrderId: online?.cancelTarget?.orderId,
        cancelledTargetOrderId: online?.cancelledTarget?.orderId,
        eligibility: online == null
            ? ActionEligibility.unknown
            : bridgeActionEligibility(online.cancelEligibility),
      ),
  ],
);

String? _cgyyCheckStatusText(int? status) => switch (status) {
  1 => '审批通过',
  2 => '待辅导员审批',
  -2 => '辅导员审批驳回',
  3 => '待副书记/副处长审批',
  -3 => '副书记/副处长审批驳回',
  4 => '待宣传部审批',
  -4 => '宣传部审批驳回',
  5 => '待国交处备案',
  -5 => '国交处备案驳回',
  6 => '待教务处审批',
  -6 => '教务处驳回',
  _ => null,
};

String _orderStatusText(BridgeCgyyOrderState state, int? checkStatus) =>
    switch (state) {
      BridgeCgyyOrderState.established => '审批通过',
      BridgeCgyyOrderState.pending => '待审批',
      BridgeCgyyOrderState.rejected =>
        _cgyyCheckStatusText(checkStatus) ?? '审批驳回',
      BridgeCgyyOrderState.cancelled => '已取消',
      BridgeCgyyOrderState.unknown => '状态待核对',
    };

CgyyOrderRecord _cgyyOrderRecord(BridgeCgyyOrder item, {String? statusText}) =>
    CgyyOrderRecord(
      id: item.id,
      venueSiteId: item.venueSiteId,
      reservationDate: item.reservationDate,
      reservationDateDetail: item.reservationDateDetail,
      venueSpaceName: item.venueSpaceName,
      campusName: item.campusName,
      venueName: item.venueName,
      siteName: item.siteName,
      reservationStartDate: item.reservationStartDate,
      reservationEndDate: item.reservationEndDate,
      orderStatus: item.orderStatus,
      checkStatus: item.checkStatus,
      activity: (
        theme: item.theme,
        purposeTypeName: item.purposeTypeName,
        joinerNum: item.joinerNum,
      ),
      statusText: statusText ?? _orderStatusText(item.state, item.checkStatus),
      checkStatusText: _cgyyCheckStatusText(item.checkStatus),
    );
