import 'package:ubaa_bindings/ubaa_bindings.dart'
    show CourseClass, Week, WeeklySchedule;
import 'package:ubaa_app/domain.dart';
import '../../support/mapping.dart'
    show bridgeCompactFields, bridgeField, bridgeCountResult;
import '../schedule/projection.dart';

/// 两个周课表入口共用纯展示投影，不读取或推断新的查询字段。
FeatureDetail bridgeMapScheduleCourseDetail(CourseClass item) => FeatureDetail(
  title: item.courseName,
  subtitle: item.courseCode,
  presentation: ScheduleCoursePresentation(
    courseCode: item.courseCode,
    courseSerialNo: item.courseSerialNo,
    credit: item.credit,
    beginTime: item.beginTime,
    endTime: item.endTime,
    beginSection: item.beginSection,
    endSection: item.endSection,
    dayOfWeek: item.dayOfWeek,
    place: item.placeName,
    weeksAndTeachers: item.weeksAndTeachers,
    teachingTarget: item.teachingTarget,
    color: item.color,
  ),
  fields: bridgeCompactFields(<FeatureField?>[
    bridgeField('时间', item.beginTime),
    bridgeField('地点', item.placeName),
    bridgeField('周次', item.weeksAndTeachers),
  ]),
);

FeatureResult bridgeWeeksResult(List<Week> items, {ConnectionMode? route}) {
  final details = [
    for (final w in items)
      FeatureDetail(
        title: w.name,
        presentation: WeekPresentation(
          requestTerm: w.term,
          responseTerm: w.term,
          number: w.serialNumber,
          current: w.curWeek,
          startDate: w.startDate,
          endDate: w.endDate,
        ),
      ),
  ];
  return bridgeCountResult(
    details.length,
    '个教学周',
    details: details,
    resolvedRoute: route,
  );
}

FeatureResult bridgeWeekResult(
  WeeklySchedule week,
  DataEvidence evidence, {
  required ConnectionMode route,
}) {
  final details = [
    for (final c in week.arrangedList) bridgeMapScheduleCourseDetail(c),
  ];
  final overview = bridgeScheduleOverview(week, details);
  return details.isEmpty
      ? FeatureResult.empty(
          overview: overview,
          evidence: evidence,
          resolvedRoute: route,
        )
      : FeatureResult.success(
          summary: '${details.length}门课程',
          overview: overview,
          details: details,
          evidence: evidence,
          resolvedRoute: route,
        );
}
