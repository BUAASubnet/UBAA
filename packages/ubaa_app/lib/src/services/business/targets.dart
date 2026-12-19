import 'package:ubaa_domain/ubaa_domain.dart';

typedef TargetField = AiBusinessField;

AiBusinessFacts siteFacts(CgyySiteRecord site) => {
  TargetField.name: site.siteName,
  TargetField.venue: site.venueName,
  TargetField.campus: site.campusName,
};

/// 时段只取在线资格所附的目标，展示字段不参与构造写入参数。
typedef BusinessSlot = ({
  CgyyReserveAction action,
  AiBusinessFacts facts,
  String label,
  String? start,
  String? end,
});

String businessLabel(Iterable<Object?> parts) => parts
    .whereType<Object>()
    .map((v) => v.toString().trim())
    .where((v) => v.isNotEmpty)
    .join(' · ');

List<BusinessSlot> venueSlots(
  FeatureResult data,
  CgyySiteRecord site,
  String date,
) {
  final result = <BusinessSlot>[];
  for (final row in data.details) {
    final p = row.space;
    final a = row.action<CgyyReserveAction>();
    if (a == null ||
        a.eligibility != ActionEligibility.allowed ||
        p is! CgyySlotRecord ||
        a.venueSiteId != site.id ||
        a.reservationDate != date ||
        a.spaceId <= 0 ||
        a.timeId <= 0 ||
        a.timeOrdinal < 0 ||
        (a.venueSpaceGroupId ?? 1) <= 0)
      continue;
    if ((
          p.spaceId,
          p.timeId,
          p.venueSiteId,
          p.reservationDate,
          p.venueSpaceGroupId,
        ) !=
        (
          a.spaceId,
          a.timeId,
          a.venueSiteId,
          a.reservationDate,
          a.venueSpaceGroupId,
        ))
      continue;
    final time = businessLabel([
      p.timeLabel ?? p.beginTime,
      if (p.timeLabel == null) p.endTime,
    ]);
    if (time.isEmpty) continue;
    result.add((
      action: a,
      facts: {
        ...siteFacts(site),
        TargetField.number: a.spaceId.toString(),
        TargetField.space: p.spaceName,
      },
      start: p.beginTime ?? p.startDate,
      end: p.endTime ?? p.endDate,
      label: businessLabel([
        site.campusName,
        site.venueName,
        site.siteName,
        date,
        p.spaceName,
        time,
        p.adminRemark,
      ]),
    ));
  }
  return result;
}

Iterable<T> spaceRecords<T extends SpaceRecord>(FeatureResult data) =>
    data.details.map((detail) => detail.space).whereType<T>();

Iterable<T> presentations<T>(FeatureResult r) =>
    r.details.map((d) => d.presentation).whereType<T>();
List<LibbookDaySchedulePresentation> bookingDays(
  FeatureResult data,
  String id,
) {
  final matches = spaceRecords<LibbookAreaScheduleRecord>(
    data,
  ).where((a) => a.id == id);
  if (matches.length != 1) return [];
  final days = matches.single.days;
  return days
      .where(
        (d) =>
            homeParseDate(d.day) != null &&
            days.where((v) => v.day == d.day).length == 1,
      )
      .toList();
}
