import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../../presentation/grades.dart';
import '../../support/mapping.dart' show bridgeToConnectionMode;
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
  final grades = value.grades.map(bridgeMapGradeRecord).toList(growable: false);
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

GradeStatistics undergraduateStatistics(Iterable<GradeRecord> courses) {
  if (courses.isEmpty)
    return const GradeStatistics(courseCount: 0, totalCredits: 0);
  final result = summarizeGrades(
    rows: [
      for (final row in courses)
        BridgeGradeFact(credit: row.credit, score: row.score),
    ],
  );
  return GradeStatistics(
    courseCount: result.courseCount,
    totalCredits: result.totalCredits,
    gpa: result.gpa,
    weightedAverage: result.weightedAverage,
    arithmeticAverage: result.arithmeticAverage,
  );
}

FeatureResult bridgeGradesResult(
  BridgeGradeData data,
  String term,
  ConnectionMode route,
) {
  final grades = [for (final g in data.grades) bridgeMapGradeRecord(g)];
  final resolvedTerm = data.termCode.trim().isNotEmpty
      ? data.termCode.trim()
      : term;
  final overview = GradesTermOverview(
    requestTerm: term,
    termCode: resolvedTerm,
    grades: grades,
    statistics: bridgeGradeStatistics(data.statistics),
    calculated: data.statistics == null
        ? undergraduateStatistics(grades)
        : null,
  );
  return projectGrades(overview, FeatureQueryView.summary, route);
}

Future<FeatureResult> bridgeReadGraduateGrades(
  BridgeClient client,
  String accountId,
) async {
  final read = await client.gradesOverview();
  return bridgeProjectGradeOverview(
    read.data,
    bridgeToConnectionMode(read.route.resolvedRoute),
    // Core 成功返回前核实全部成绩页，分页不完整会返回错误。
    evidence: DataEvidence(
      accountId: accountId,
      origin: DataOrigin.online,
      fetchedAt: DateTime.now(),
      complete: read.data.graduate,
      savedForOffline: false,
    ),
  );
}
