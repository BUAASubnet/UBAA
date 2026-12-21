import '../common/error.dart';
import 'presentation.dart';
import 'grade_record.dart';
import 'data_evidence.dart';

/// 只读结果的集合级统计，不从局部搜索或分页重新计算。
sealed class FeatureOverview {
  const FeatureOverview();
}

final class SpocTermOverview extends FeatureOverview {
  const SpocTermOverview({
    required this.termCode,
    this.termName,
    this.assignments = const [],
  });
  final List<({String assignmentId, String courseId, String title})>
  assignments;
  final String termCode;
  final String? termName;
}

final class BykcOverview extends FeatureOverview {
  BykcOverview({
    Iterable<BykcCourseRecord> courses = const [],
    Iterable<({String category, int? completed, int? required})> progress =
        const [],
  }) : courses = List.unmodifiable(courses),
       progress = List.unmodifiable(progress);
  final List<BykcCourseRecord> courses;
  final List<({String category, int? completed, int? required})> progress;
}

final class BykcCourseRecord {
  const BykcCourseRecord({
    required this.id,
    required this.title,
    this.recordId,
    this.category,
    this.start,
    this.end,
    this.campus = const [],
    this.location,
    this.status,
    this.capacity,
    this.selected,
    this.checkin,
    this.selectable,
    this.alreadySelected,
  });
  final int id;
  final String title;
  final int? recordId, capacity, selected, checkin;
  final String? category, start, end, location, status;
  final List<String> campus;
  final bool? selectable, alreadySelected;
}

final class EvaluationProgressOverview extends FeatureOverview {
  const EvaluationProgressOverview({
    required this.totalCourses,
    required this.evaluatedCourses,
    required this.pendingCourses,
  });
  final int totalCourses;
  final int evaluatedCourses;
  final int pendingCourses;
}

/// 阳光集合概要来自公开统计，不由当前记录页重新计数。
final class YgdkOverview extends FeatureOverview {
  const YgdkOverview({
    required this.termCount,
    required this.classifyId,
    required this.classifyName,
    required this.defaultItemId,
    required this.defaultItemName,
    this.termId,
    this.termName,
    this.termTarget,
    this.weekCount,
    this.weekTarget,
    this.monthCount,
    this.monthTarget,
    this.dayCount,
    this.goodCount,
    this.records,
  });
  final int classifyId, defaultItemId;
  final int? termCount;
  final String classifyName, defaultItemName;
  final int? termId, termTarget, weekCount, weekTarget;
  final int? monthCount, monthTarget, dayCount, goodCount;
  final String? termName;

  /// null表示尚未请求首页记录；空成功和局部失败由该对象分别表达。
  final YgdkHomeRecords? records;
}

final class YgdkHomeRecords {
  const YgdkHomeRecords({
    required this.page,
    required this.size,
    this.content = const [],
    this.total,
    this.hasMore,
    this.errorCode,
    this.classifyId,
    this.evidence,
  });
  final int page, size;
  final List<YgdkRecordPresentation> content;
  final int? total;
  final bool? hasMore;
  final UbaaErrorCode? errorCode;

  /// 记录页独立于概览统计的分类与来源时间。
  final int? classifyId;
  final DataEvidence? evidence;
}

/// 单学期完整成绩集合，独立于已出/待出视图与本地搜索。
final class GradesTermOverview extends FeatureOverview {
  const GradesTermOverview({
    required this.requestTerm,
    required this.termCode,
    required this.grades,
    this.statistics,
    this.calculated,
  });
  final GradeStatistics? calculated;
  final String requestTerm, termCode;
  final List<GradeRecord> grades;
  final GraduateGradeStatistics? statistics;
  GradeStatistics get summary => statistics == null
      ? calculated ?? GradeStatistics.credits(grades)
      : GradeStatistics.fromGraduate(statistics!, grades);
}

/// 已选博雅查询实际使用的学校学期范围，不推断当前学期。
final class BykcChosenOverview extends FeatureOverview {
  const BykcChosenOverview({
    required this.semesterStart,
    required this.semesterEnd,
  });
  final String semesterStart, semesterEnd;
}

/// 完整周课表的节次元数据，空周和本地筛选仍保留完整时间轴。
final class ScheduleWeekOverview extends FeatureOverview {
  const ScheduleWeekOverview({required this.code, required this.sectionTimes});
  final String code;
  final List<ScheduleSectionTime> sectionTimes;
}

/// 首页单日课表的确切日期与真实教学周，不持久化另一份课表。
final class HomeScheduleOverview extends FeatureOverview {
  const HomeScheduleOverview({required this.date, required this.week});
  final String date;
  final WeekPresentation week;
}

final class GraduateGradeTerm {
  const GraduateGradeTerm({
    required this.code,
    required this.name,
    required this.statistics,
  });
  final String code, name;
  final GraduateGradeStatistics statistics;
}

/// 研究生完整历史成绩，学期列表来自成绩系统。
final class GraduateGradesOverview extends FeatureOverview {
  const GraduateGradesOverview({
    required this.grades,
    required this.terms,
    required this.statistics,
  });
  final List<GradeRecord> grades;
  final List<GraduateGradeTerm> terms;
  final GraduateGradeStatistics statistics;
}
