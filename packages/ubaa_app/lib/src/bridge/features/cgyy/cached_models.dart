part of 'projection.dart';

bool bridgeIsCgyyCacheQuery(FeatureId feature, FeatureQuery query) =>
    feature == FeatureId.cgyy &&
    {
      FeatureQueryView.summary,
      FeatureQueryView.cgyyPurposeTypes,
      FeatureQueryView.cgyyDayInfo,
      FeatureQueryView.cgyyOrders,
      FeatureQueryView.cgyyOrderDetail,
    }.contains(query.view);

BridgeCgyyOrder bridgeCachedCgyyOrder(BridgeCachedCgyyOrder v) =>
    BridgeCgyyOrder(
      id: v.id,
      state: v.state,
      venueSiteId: v.venueSiteId,
      reservationDate: v.reservationDate,
      reservationDateDetail: v.reservationDateDetail,
      venueSpaceName: v.venueSpaceName,
      campusName: v.campusName,
      venueName: v.venueName,
      siteName: v.siteName,
      reservationStartDate: v.reservationStartDate,
      reservationEndDate: v.reservationEndDate,
      orderStatus: v.orderStatus,
      checkStatus: v.checkStatus,
      theme: v.theme,
      purposeTypeName: v.purposeTypeName,
      joinerNum: v.joinerNum,
      cancelEligibility: BridgeActionEligibility.unknown,
      cancelTarget: null,
      cancelledTarget: null,
    );

BridgeCgyyOrdersPage bridgeCachedCgyyOrdersPage(BridgeCachedCgyyOrdersPage v) =>
    BridgeCgyyOrdersPage(
      complete: true,
      content: v.content.map(bridgeCachedCgyyOrder).toList(),
      totalElements: v.totalElements,
      totalPages: v.totalPages,
      size: v.size,
      number: v.number,
    );
