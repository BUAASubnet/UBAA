import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/mapping.dart'
    show bridgeCompactFields, bridgeField, bridgeCountResult;
import '../schedule/projection.dart';

/// 两个周课表入口共用纯展示投影，不读取或推断新的查询字段。
FeatureDetail bridgeMapScheduleCourseDetail(BridgeCourseClass item) =>
    FeatureDetail(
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

FeatureDetail bridgeMapExamDetail(
  BridgeExam item, {
  required bool arranged,
  String? requestTerm,
}) => FeatureDetail(
  title: item.courseName,
  subtitle: item.examTimeDescription ?? item.examDate,
  presentation: ExamPresentation(
    arranged: arranged,
    requestTerm: requestTerm,
    courseNo: item.courseNo,
    date: item.examDate,
    description: item.examTimeDescription,
    startTime: item.startTime,
    endTime: item.endTime,
    place: item.examPlace,
    seat: item.examSeatNo,
    week: item.week,
    status: item.examStatus,
    type: item.examType,
    taskId: item.taskId,
  ),
  fields: bridgeCompactFields(<FeatureField?>[
    bridgeField(
      '时间',
      item.startTime == null || item.endTime == null
          ? null
          : '${item.startTime}–${item.endTime}',
    ),
    bridgeField('地点', item.examPlace),
    bridgeField('座位', item.examSeatNo),
    bridgeField('类型', item.examType),
  ]),
);

GradePresentation bridgeMapGradePresentation(BridgeGrade item) =>
    GradePresentation(
      courseName: item.courseName,
      courseCode: item.courseCode,
      score: item.score,
      gradePoint: item.gradePoint,
      credit: item.credit,
      courseType: item.courseType,
      scoreType: item.scoreType,
      termCode: item.termCode,
    );

FeatureResult bridgeWeeksResult(
  List<BridgeWeek> items, {
  ConnectionMode? route,
}) {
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
  BridgeWeeklySchedule week,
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

FeatureResult bridgeExamsResult(
  BridgeExamArrangement data,
  String term,
  ConnectionMode route,
) {
  final details = [
    for (final e in data.arranged)
      bridgeMapExamDetail(e, arranged: true, requestTerm: term),
    for (final e in data.notArranged)
      bridgeMapExamDetail(e, arranged: false, requestTerm: term),
  ];
  return bridgeCountResult(
    details.length,
    '场考试',
    details: details,
    resolvedRoute: route,
  );
}
