import 'presentation/cgyy_models.dart';
import 'presentation/libbook_models.dart';

sealed class SpaceRecord {
  const SpaceRecord();
}

final class ClassroomRecord extends SpaceRecord {
  const ClassroomRecord({
    required this.roomId,
    this.name = '',
    required this.floorId,
    required this.floorName,
    required this.availableSections,
    this.queryDate,
    this.campus,
  });

  final String roomId;
  final String name;
  final String floorId;
  final String floorName;
  final String availableSections;

  /// 本次只读请求的日期与校区，缺失时不能假定属于当前筛选。
  final String? queryDate;
  final int? campus;

  /// 冻结节次为逗号分隔令牌；保持顺序，不把缺失/非法文本转换为数字。
  List<String> get sectionTokens => List<String>.unmodifiable(
    availableSections
        .split(',')
        .map((value) => value.trim())
        .where((value) => value.isNotEmpty),
  );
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

// 原始公开值与读取归属；写入资格和目标始终位于独立action。

sealed class LibbookCatalogRecord extends SpaceRecord {
  const LibbookCatalogRecord();
}

final class LibbookLibraryRecord extends LibbookCatalogRecord {
  const LibbookLibraryRecord({
    required this.id,
    required this.name,
    required this.freeNum,
    required this.totalNum,
    required this.queryDate,
    required this.storeys,
  });
  final String id;
  final String name;
  final int freeNum;
  final int totalNum;
  final String queryDate;
  final List<LibbookStoreyPresentation> storeys;
}

final class LibbookAreaRecord extends LibbookCatalogRecord {
  const LibbookAreaRecord({
    required this.id,
    required this.name,
    required this.areaName,
    required this.premisesId,
    required this.storeyId,
    required this.freeNum,
    required this.totalNum,
    required this.queryDate,
  });
  final String id;
  final String name;
  final String areaName;
  final String premisesId;
  final String storeyId;
  final int freeNum;
  final int totalNum;
  final String queryDate;
}

final class LibbookAreaDetailRecord extends LibbookCatalogRecord {
  const LibbookAreaDetailRecord({
    required this.id,
    required this.name,
    required this.availableDates,
    required this.timeSlots,
  });
  final String id;
  final String name;
  final List<String> availableDates;

  /// 公开合同没有日期与时段关联，不得据此自动给某个日期配对。
  final List<LibbookTimeSlotPresentation> timeSlots;
}

/// 同一次分区读取的逐日日程，日期与时段的关联由 Core 保留。
final class LibbookAreaScheduleRecord extends LibbookCatalogRecord {
  const LibbookAreaScheduleRecord({
    required this.id,
    required this.name,
    required this.days,
  });
  final String id;
  final String name;
  final List<LibbookDaySchedulePresentation> days;
}

final class LibbookSeatRecord extends LibbookCatalogRecord {
  const LibbookSeatRecord({
    required this.id,
    required this.name,
    required this.number,
    required this.status,
    required this.statusName,
    required this.areaId,
    required this.queryDate,
    required this.segment,
    required this.startTime,
    required this.endTime,
  });
  final String id;
  final String name;
  final String number;
  final int? status;
  final String statusName;
  final String areaId;
  final String queryDate;
  final String segment;
  final String startTime;
  final String endTime;
}

final class LibbookBookingRecord extends SpaceRecord {
  const LibbookBookingRecord({
    required this.id,
    required this.name,
    required this.areaName,
    required this.seatNumber,
    required this.day,
    required this.beginTime,
    required this.endTime,
    required this.status,
    required this.statusName,
  });
  final String id;
  final String name;
  final String areaName;
  final String seatNumber;
  final String day;
  final String beginTime;
  final String endTime;
  final int? status;
  final String statusName;
}
