import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import 'projection.dart';

GraduateGradeStatistics? bridgeGradeStatistics(BridgeGradeStatistics? s) =>
    s == null
    ? null
    : GraduateGradeStatistics(
        gpa: s.gpa,
        averageScore: s.averageScore,
        gpaCredits: s.gpaCredits,
        averageCredits: s.averageCredits,
      );

FeatureResult bridgeProjectGradeOverview(
  BridgeGradeOverview value,
  ConnectionMode route, {
  DataEvidence? evidence,
}) {
  final grades = value.grades
      .map(bridgeMapGradePresentation)
      .toList(growable: false);
  final terms = value.terms
      .map(
        (t) => GraduateGradeTerm(
          code: t.termCode,
          name: t.termName,
          statistics: bridgeGradeStatistics(t.statistics)!,
        ),
      )
      .toList(growable: false);
  final statistics = bridgeGradeStatistics(value.statistics);
  if (!value.graduate) {
    return FeatureResult.empty(resolvedRoute: route, evidence: evidence);
  }
  if (statistics == null) {
    return FeatureResult.failure(
      UbaaErrorMapper.fromCode(UbaaErrorCode.upstreamChanged),
    );
  }
  return FeatureResult.success(
    summary: '${grades.length}门课程成绩',
    resolvedRoute: route,
    evidence: evidence,
    overview: GraduateGradesOverview(
      grades: grades,
      terms: terms,
      statistics: statistics,
    ),
  );
}
