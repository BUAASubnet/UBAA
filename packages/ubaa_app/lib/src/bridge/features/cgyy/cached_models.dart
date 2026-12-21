part of 'projection.dart';

FeatureResult bridgeMapCachedCgyyOrders(
  CgyyOrdersPage data,
  ConnectionMode route,
) => _orders(
  [
    for (final item in data.content)
      _orderDetail(
        _cachedOrder(item),
        cgyyOrderState(
          orderStatus: item.orderStatus,
          checkStatus: item.checkStatus,
        ),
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

FeatureResult bridgeMapCachedCgyyDetail(CgyyOrder item, ConnectionMode route) =>
    _orderResult(
      _orderDetail(
        _cachedOrder(item),
        cgyyOrderState(
          orderStatus: item.orderStatus,
          checkStatus: item.checkStatus,
        ),
      ),
      route,
    );

CgyyOrderRecord _cachedOrder(CgyyOrder item) => CgyyOrderRecord(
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
  statusText: _orderStatusText(
    cgyyOrderState(
      orderStatus: item.orderStatus,
      checkStatus: item.checkStatus,
    ),
    item.checkStatus,
  ),
  checkStatusText: _cgyyCheckStatusText(item.checkStatus),
);
