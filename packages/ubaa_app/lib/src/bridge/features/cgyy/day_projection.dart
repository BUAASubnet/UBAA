part of 'projection.dart';

FeatureResult bridgeMapCgyyDayInfo(
  BridgeCgyyDayInfo data,
  ConnectionMode route, {
  bool persisted = false,
}) {
  final details = <FeatureDetail>[
    FeatureDetail(
      title: '预约时间',
      presentation: CgyyDayPresentation(
        venueSiteId: data.venueSiteId,
        reservationDate: data.reservationDate,
        availableDates: List.unmodifiable(data.availableDates),
        timeSlots: List.unmodifiable(
          data.timeSlots.map(
            (time) => CgyyTimePresentation(
              id: time.id,
              beginTime: time.beginTime,
              endTime: time.endTime,
              label: time.label,
            ),
          ),
        ),
        spaces: List.unmodifiable(
          data.spaces.map(
            (space) => CgyySpacePresentation(
              spaceId: space.spaceId,
              spaceName: space.spaceName,
              venueSiteId: space.venueSiteId,
              venueSpaceGroupId: space.venueSpaceGroupId,
            ),
          ),
        ),
        reservationTotalNum: data.reservationTotalNum,
      ),
      fields: bridgeCompactFields([
        bridgeField('站点 ID', '${data.venueSiteId}'),
        bridgeField('日期', data.reservationDate),
        bridgeField('可选日期', data.availableDates.join('、')),
      ]),
    ),
  ];
  for (final space in data.spaces) {
    for (final slot in space.slots) {
      final matching = data.timeSlots
          .where((time) => time.id == slot.timeId)
          .toList();
      // 重复编号没有唯一时间含义，保留原槽位但不借用第一项标签。
      final time = matching.length == 1 ? matching.single : null;
      final eligibility = _toCgyyActionEligibility(slot.reservationEligibility);
      final target = slot.reservationTarget;
      final usable = _usableTarget(eligibility, target);
      details.add(
        FeatureDetail(
          title: '${space.spaceName} ${time?.label ?? '时段 ${slot.timeId}'}',
          presentation: CgyySlotPresentation(
            venueSiteId: space.venueSiteId,
            reservationDate: data.reservationDate,
            spaceId: space.spaceId,
            spaceName: space.spaceName,
            venueSpaceGroupId: space.venueSpaceGroupId,
            timeId: slot.timeId,
            reservationStatus: slot.reservationStatus,
            beginTime: time?.beginTime,
            endTime: time?.endTime,
            timeLabel: time?.label,
            startDate: slot.startDate,
            endDate: slot.endDate,
            adminRemark: slot.adminRemark,
            alreadyNum: _alreadyNum(data.reservationTotalNum, slot.freeNum),
          ),
          fields: bridgeCompactFields([
            bridgeField('站点 ID', '${data.venueSiteId}'),
            bridgeField('日期', data.reservationDate),
            bridgeField('空间 ID', '${space.spaceId}'),
            bridgeField('空间组 ID', space.venueSpaceGroupId?.toString()),
            bridgeField('时段 ID', '${slot.timeId}'),
            bridgeField('开始时间', time?.beginTime),
            bridgeField('结束时间', time?.endTime),
            bridgeField('状态码', slot.reservationStatus?.toString()),
            if (!persisted)
              bridgeField(
                '可预约',
                usable
                    ? '是'
                    : eligibility == ActionEligibility.denied
                    ? '否'
                    : '无法确认',
              ),
          ]),
          actions: [
            if (usable && target != null)
              CgyyReserveAction(
                venueSiteId: target.venueSiteId,
                reservationDate: target.reservationDate.trim(),
                spaceId: target.spaceId,
                timeId: target.timeId,
                venueSpaceGroupId: target.venueSpaceGroupId,
                timeOrdinal: target.timeOrdinal,
                eligibility: eligibility,
              ),
          ],
        ),
      );
    }
  }
  // 无可预约项仍有日期和空间信息，不能归为整个页面空结果。
  return FeatureResult.success(
    summary: '${data.spaces.length} 个研讨室 · ${details.length - 1} 个时段',
    details: details,
    resolvedRoute: route,
  );
}

/// 可预约且目标各编号齐全时，才生成可提交的预约动作。
bool _usableTarget(
  ActionEligibility eligibility,
  BridgeCgyyReservationTarget? target,
) =>
    eligibility == ActionEligibility.allowed &&
    target != null &&
    target.venueSiteId > 0 &&
    target.reservationDate.trim().isNotEmpty &&
    target.spaceId > 0 &&
    target.timeId > 0 &&
    target.timeOrdinal >= 0 &&
    (target.venueSpaceGroupId == null || target.venueSpaceGroupId! > 0);

/// Bridge 只给出剩余名额；界面按官网显示“已约/总数”，在此换算回已约人数。
int? _alreadyNum(int? total, int? free) =>
    total == null || free == null ? null : (total - free).clamp(0, total);
