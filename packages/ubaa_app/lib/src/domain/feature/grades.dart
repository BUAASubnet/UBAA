import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        Grade,
        GradeData,
        GradeOverview,
        GradeStatistics,
        GradeTermStatistics,
        UndergraduateGradeStatistics;

import '../common/error.dart';
import '../common/route.dart';
import '../store/read_result.dart';
import 'data_evidence.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        Grade,
        GradeData,
        GradeOverview,
        GradeStatistics,
        GradeTermStatistics,
        UndergraduateGradeStatistics;

extension GradeDisplayX on Grade {
  String get displayTitle {
    final name = courseName?.trim();
    if (name != null && name.isNotEmpty) return name;
    final code = courseCode?.trim();
    if (code != null && code.isNotEmpty) return code;
    return '课程';
  }

  bool get hasScore => score?.trim().isNotEmpty ?? false;

  Iterable<String> get searchValues => <String?>[
    courseName,
    courseCode,
    score,
    gradePoint,
    credit?.toString(),
    courseType,
    scoreType,
    termCode,
  ].whereType<String>();
}

/// 供成绩概览卡展示的轻量指标容器；所有 GPA/均分聚合均由 Rust Core 完成。
final class GradeSummaryMetrics {
  const GradeSummaryMetrics({
    required this.courseCount,
    this.totalCredits,
    this.gpa,
    this.weightedAverage,
    this.arithmeticAverage,
  });

  final int courseCount;
  final double? totalCredits;
  final double? gpa;
  final double? weightedAverage;
  final double? arithmeticAverage;

  factory GradeSummaryMetrics.fromUndergraduate(
    UndergraduateGradeStatistics stats,
  ) => GradeSummaryMetrics(
    courseCount: stats.courseCount,
    totalCredits: stats.totalCredits,
    gpa: stats.gpa,
    weightedAverage: stats.weightedAverage,
    arithmeticAverage: stats.arithmeticAverage,
  );

  factory GradeSummaryMetrics.fromGraduate(
    GradeStatistics stats,
    Iterable<Grade> grades,
  ) => GradeSummaryMetrics(
    courseCount: grades.length,
    totalCredits: grades.fold<double>(0, (sum, g) => sum + (g.credit ?? 0)),
    gpa: stats.gpa,
    weightedAverage: stats.averageScore,
  );

  factory GradeSummaryMetrics.credits(Iterable<Grade> grades) =>
      GradeSummaryMetrics(
        courseCount: grades.length,
        totalCredits: grades.fold<double>(
          0,
          (sum, grade) => sum + (grade.credit ?? 0),
        ),
      );
}

extension GradeDataSummaryX on GradeData {
  bool get isGraduate => statistics != null;

  GradeSummaryMetrics get summary {
    if (statistics case final grad?) {
      return GradeSummaryMetrics.fromGraduate(grad, grades);
    }
    if (undergraduateStatistics case final ug?) {
      return GradeSummaryMetrics.fromUndergraduate(ug);
    }
    return GradeSummaryMetrics.credits(grades);
  }
}

/// 一项真实学期的完整读取结果，失败与空集合分别保留。
final class GradeTermRead {
  const GradeTermRead({
    required this.code,
    required this.name,
    this.result,
    this.error,
  });

  final String code, name;
  final ReadResult<GradeData>? result;
  final UiError? error;

  UiError? get effectiveError => error ?? result?.partialError;

  /// 仅当本次读取无错且返回学期与请求学期一致时视为有效。
  GradeData? get validData {
    final res = result;
    if (error != null || res == null || res.partialError != null) {
      return null;
    }
    final resolved = res.data.termCode.trim();
    if (code.isNotEmpty && resolved != code) return null;
    return res.data;
  }

  ConnectionMode? get resolvedRoute => result?.resolvedRoute;
}

final class GradesAggregate {
  const GradesAggregate({
    this.terms = const [],
    this.error,
    this.termsEvidence,
    this.undergraduateStatistics,
    this.graduateStatistics,
    this.missingGraduateStatistics = false,
    this.currentTermCode,
  });

  /// 学期索引中唯一标记为当前的学期；缺少标记时为空。
  final String? currentTermCode;
  final DataEvidence? termsEvidence;
  final UndergraduateGradeStatistics? undergraduateStatistics;
  final GradeStatistics? graduateStatistics;
  final bool missingGraduateStatistics;
  final List<GradeTermRead> terms;
  final UiError? error;

  int get loadedTerms => terms.where((t) => t.validData != null).length;

  bool get isComplete =>
      error == null &&
      termsEvidence?.complete != false &&
      loadedTerms == terms.length &&
      terms.every(
        (term) =>
            term.effectiveError == null &&
            term.result?.evidence?.complete != false,
      );

  bool get hasSavedData =>
      termsEvidence?.origin == DataOrigin.persisted ||
      terms.any(
        (term) => term.result?.evidence?.origin == DataOrigin.persisted,
      );

  String get partialNotice => '部分统计 · 已读取 $loadedTerms/${terms.length} 个学期';

  Iterable<Grade> get courses =>
      terms.expand((t) => t.validData?.grades ?? const <Grade>[]);

  GradeSummaryMetrics get statistics {
    if (graduateStatistics case final grad?) {
      return GradeSummaryMetrics.fromGraduate(grad, courses);
    }
    if (undergraduateStatistics case final ug?) {
      return GradeSummaryMetrics.fromUndergraduate(ug);
    }
    if (missingGraduateStatistics) {
      return GradeSummaryMetrics(courseCount: courses.length);
    }
    final valid = [
      for (final term in terms)
        if (term.validData case final data?) data,
    ];
    if (valid.length == 1) {
      return valid.single.summary;
    }
    return GradeSummaryMetrics.credits(courses);
  }
}

/// 本地集合先经回调交付；Future 报告本次在线更新结束，二者都不授予写资格。
typedef GradesAggregateLoader =
    Future<GradesAggregate> Function(
      bool forceRefresh,
      void Function(GradesAggregate) onProgress,
    );
