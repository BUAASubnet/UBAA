import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeClient, BridgeReadMode, GradeData, GradeOverview;
import 'package:ubaa_app/domain.dart';

import '../../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../../../presentation/grades.dart';
import '../../support/mapping.dart' show bridgeRequireOnlineRead;
import 'projection.dart';

FeatureResult bridgeProjectGradeOverview(
  GradeOverview value,
  ConnectionMode route, {
  DataEvidence? evidence,
}) {
  final grades = value.grades.map(bridgeMapGradeRecord).toList(growable: false);
  final terms = value.terms
      .map(
        (t) => GraduateGradeTerm(
          code: t.termCode,
          name: t.termName,
          statistics: t.statistics,
        ),
      )
      .toList(growable: false);
  final statistics = value.statistics;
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

FeatureResult bridgeGradesResult(
  GradeData data,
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
    statistics: data.statistics,
    calculated: switch (data.undergraduateStatistics) {
      final stats? => GradeStatistics.fromUndergraduate(stats),
      null => null,
    },
  );
  return projectGrades(overview, FeatureQueryView.summary, route);
}

Future<FeatureResult> bridgeReadGraduateGrades(
  BridgeClient client,
  String accountId,
) async {
  final (data, meta) = bridgeRequireOnlineRead(
    await client.gradesOverview(mode: BridgeReadMode.auto),
  );
  return bridgeProjectGradeOverview(
    data,
    meta.route,
    // Core 成功返回前核实全部成绩页，分页不完整会返回错误。
    evidence: DataEvidence(
      accountId: accountId,
      origin: DataOrigin.online,
      fetchedAt: DateTime.now(),
      complete: data.graduate && meta.complete,
      savedForOffline: false,
    ),
  );
}
