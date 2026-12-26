import 'presentation.dart';
import 'grade_record.dart';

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
