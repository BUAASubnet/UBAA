import '../common/error.dart';
import 'presentation.dart';
import 'data_evidence.dart';

/// 只读结果的集合级统计，不从局部搜索或分页重新计算。
sealed class FeatureOverview {
  const FeatureOverview();
}

final class SpocTermOverview extends FeatureOverview {
  const SpocTermOverview({required this.termCode, this.termName});
  final String termCode;
  final String? termName;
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
  });
  final String requestTerm, termCode;
  final List<GradePresentation> grades;
  final GraduateGradeStatistics? statistics;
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

/// Core 对研究生成绩计算的独立加权统计。
final class GraduateGradeStatistics {
  const GraduateGradeStatistics({
    this.gpa,
    this.averageScore,
    required this.gpaCredits,
    required this.averageCredits,
  });
  final double? gpa, averageScore;
  final double gpaCredits, averageCredits;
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
  final List<GradePresentation> grades;
  final List<GraduateGradeTerm> terms;
  final GraduateGradeStatistics statistics;
}
