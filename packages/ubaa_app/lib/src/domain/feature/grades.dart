import '../common/error.dart';
import '../common/route.dart';
import 'overview.dart';
import 'result.dart';
import 'data_evidence.dart';

import 'grade_record.dart';

export 'grade_record.dart';

/// 一项真实学期的完整读取结果，失败与空集合分别保留。
final class GradeTermRead {
  const GradeTermRead({
    required this.code,
    required this.name,
    required this.result,
  });
  final String code, name;
  final FeatureResult result;
  GradesTermOverview? get overview {
    final value = result.overview;
    return result.error == null &&
            value is GradesTermOverview &&
            value.requestTerm == code &&
            value.termCode == code
        ? value
        : null;
  }

  ConnectionMode? get resolvedRoute => result.resolvedRoute;
}

final class GradesAggregate {
  const GradesAggregate({
    this.terms = const [],
    this.error,
    this.termsEvidence,
    this.coreStatistics,
    this.currentTermCode,
  });

  /// 学期索引中唯一标记为当前的学期；缺少标记时为空。
  final String? currentTermCode;
  final DataEvidence? termsEvidence;
  final GradeStatistics? coreStatistics;
  final List<GradeTermRead> terms;
  final UiError? error;
  int get loadedTerms => terms.where((t) => t.overview != null).length;
  bool get isComplete =>
      error == null &&
      termsEvidence?.complete != false &&
      loadedTerms == terms.length &&
      terms.every((term) => term.result.evidence?.complete != false);
  bool get hasSavedData =>
      termsEvidence?.origin == DataOrigin.persisted ||
      terms.any((term) => term.result.evidence?.origin == DataOrigin.persisted);
  String get partialNotice => '部分统计 · 已读取 $loadedTerms/${terms.length} 个学期';
  Iterable<GradeRecord> get courses =>
      terms.expand((t) => t.overview?.grades ?? const <GradeRecord>[]);

  GradeStatistics get statistics {
    if (coreStatistics != null) return coreStatistics!;
    final grades = courses.toList(growable: false);
    final stats = terms
        .map((t) => t.overview?.statistics)
        .toList(growable: false);
    if (stats.every((value) => value == null)) {
      final calculated = [
        for (final term in terms)
          if (term.overview?.calculated case final calc?) calc,
      ];
      if (terms.isNotEmpty && calculated.length == terms.length) {
        return calculated.length == 1
            ? calculated.single
            : GradeStatistics.combineUndergraduate(calculated);
      }
      if (calculated.isNotEmpty) {
        return GradeStatistics.combineUndergraduate(calculated);
      }
      return GradeStatistics.credits(grades);
    }
    var points = 0.0, scores = 0.0, gpaCredits = 0.0, averageCredits = 0.0;
    for (final value in stats) {
      if (value == null)
        return GradeStatistics(courseCount: grades.length, totalCredits: null);
      if (value.gpa != null) {
        points += value.gpa! * value.gpaCredits;
        gpaCredits += value.gpaCredits;
      }
      if (value.averageScore != null) {
        scores += value.averageScore! * value.averageCredits;
        averageCredits += value.averageCredits;
      }
    }
    return GradeStatistics.fromGraduate(
      GraduateGradeStatistics(
        gpa: gpaCredits > 0 ? points / gpaCredits : null,
        averageScore: averageCredits > 0 ? scores / averageCredits : null,
        gpaCredits: gpaCredits,
        averageCredits: averageCredits,
      ),
      grades,
    );
  }
}

/// 本地集合先经回调交付；Future报告本次在线更新结束，二者都不授予写资格。
typedef GradesAggregateLoader =
    Future<GradesAggregate> Function(
      bool forceRefresh,
      void Function(GradesAggregate) onProgress,
    );
