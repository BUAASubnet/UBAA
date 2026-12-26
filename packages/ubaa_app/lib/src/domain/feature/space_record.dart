import 'presentation/cgyy_models.dart';

sealed class SpaceRecord {
  const SpaceRecord();
}

final class CgyySiteRecord extends SpaceRecord {
  const CgyySiteRecord({
    required this.id,
    required this.siteName,
    required this.venueName,
    required this.campusName,
    this.seatCount,
    this.reservationSpaceCount,
    this.openStartDate,
    this.openEndDate,
    this.queryDate,
  });
  final int id;
  final String siteName, venueName, campusName;
  final int? seatCount, reservationSpaceCount;
  final String? openStartDate, openEndDate;

  /// 读取站点时应用持有的查询日期，用于后续日期空间查询。
  final String? queryDate;
}

final class CgyyDayRecord extends SpaceRecord {
  const CgyyDayRecord({
    required this.venueSiteId,
    required this.reservationDate,
    required this.availableDates,
    required this.timeSlots,
    required this.spaces,
    this.reservationTotalNum,
  });
  final int venueSiteId;
  final String reservationDate;
  final List<String> availableDates;
  final List<CgyyTimePresentation> timeSlots;
  final List<CgyySpacePresentation> spaces;
  final int? reservationTotalNum;
}

/// 仅描述读取到的时段；可点击预约必须另取独立typed action。
final class CgyySlotRecord extends SpaceRecord {
  const CgyySlotRecord({
    required this.venueSiteId,
    required this.reservationDate,
    required this.spaceId,
    required this.spaceName,
    required this.timeId,
    this.venueSpaceGroupId,
    this.reservationStatus,
    this.beginTime,
    this.endTime,
    this.timeLabel,
    this.startDate,
    this.endDate,
    this.adminRemark,
    this.alreadyNum,
  });
  final int venueSiteId, spaceId, timeId;
  final String reservationDate, spaceName;
  final int? venueSpaceGroupId, reservationStatus;
  final String? beginTime, endTime, timeLabel, startDate, endDate;

  /// 场馆管理员占用说明（如“教学使用”），只用于展示。
  final String? adminRemark;

  /// 已约人数；与日表 `reservationTotalNum` 一起显示“已约/总数”。
  final int? alreadyNum;
}

final class CgyyOrderRecord extends SpaceRecord {
  const CgyyOrderRecord({
    required this.id,
    this.venueSiteId,
    this.reservationDate,
    this.reservationDateDetail,
    this.venueSpaceName,
    this.campusName,
    this.venueName,
    this.siteName,
    this.reservationStartDate,
    this.reservationEndDate,
    this.orderStatus,
    this.checkStatus,
    this.activity,
    required this.statusText,
    this.checkStatusText,
  });
  final int id;
  final int? venueSiteId, orderStatus, checkStatus;
  final ({String? theme, String? purposeTypeName, int? joinerNum})? activity;
  final String? reservationDate,
      reservationDateDetail,
      venueSpaceName,
      campusName,
      venueName,
      siteName,
      reservationStartDate,
      reservationEndDate,
      checkStatusText;
  final String statusText;
}
