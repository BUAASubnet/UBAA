/// 上一次研讨室预约填写内容，仅作表单默认值，不含时段与学校写入资格。
final class CgyyReservationDefaults {
  const CgyyReservationDefaults({
    this.phone = '',
    this.theme = '',
    this.purposeType,
    this.joinerNum = '',
    this.activityContent = '',
    this.joiners = '',
    this.isPhilosophySocialSciences = false,
    this.isOffSchoolJoiner = false,
  });
  final String phone, theme, joinerNum, activityContent, joiners;
  final int? purposeType;
  final bool isPhilosophySocialSciences, isOffSchoolJoiner;
}

final class CgyyTimePresentation {
  const CgyyTimePresentation({
    required this.id,
    required this.beginTime,
    required this.endTime,
    required this.label,
  });
  final int id;
  final String beginTime, endTime, label;
}

final class CgyySpacePresentation {
  const CgyySpacePresentation({
    required this.spaceId,
    required this.spaceName,
    required this.venueSiteId,
    this.venueSpaceGroupId,
  });
  final int spaceId, venueSiteId;
  final String spaceName;
  final int? venueSpaceGroupId;
}
