import 'package:ubaa_app/domain.dart';

import '../bridge/bridge_adapter.dart';

/// 委托权威 Rust 同步 FFI 合并跨学期本/研成绩统计，Dart 侧不实现任何 GPA 运算。
({
  UndergraduateGradeStatistics? undergraduate,
  GradeStatistics? graduate,
  bool missingGraduate,
})
combineGradesAggregateStatistics(
  Iterable<GradeTermRead> terms, {
  BridgeSessionClient? client,
}) {
  final valid = [
    for (final term in terms)
      if (term.validData case final data?) data,
  ];
  if (valid.isEmpty) {
    return (undergraduate: null, graduate: null, missingGraduate: false);
  }
  final graduateStats = [for (final data in valid) data.statistics];
  if (graduateStats.any((value) => value != null)) {
    if (graduateStats.any((value) => value == null)) {
      return (undergraduate: null, graduate: null, missingGraduate: true);
    }
    final nonNull = graduateStats.cast<GradeStatistics>();
    final combined = nonNull.length == 1
        ? nonNull.single
        : client?.combineGraduateStatistics(nonNull);
    return (
      undergraduate: null,
      graduate: combined,
      missingGraduate: combined == null,
    );
  }
  final calculated = [
    for (final data in valid)
      if (data.undergraduateStatistics case final calc?) calc,
  ];
  if (calculated.isEmpty) {
    return (undergraduate: null, graduate: null, missingGraduate: false);
  }
  final combined = calculated.length == 1
      ? calculated.single
      : client?.combineUndergraduateStatistics(calculated);
  return (undergraduate: combined, graduate: null, missingGraduate: false);
}

GradesAggregate projectGraduateAggregate(
  GradeOverview overview,
  ConnectionMode? route, {
  DataEvidence? evidence,
  String? currentTermCode,
}) => GradesAggregate(
  currentTermCode: currentTermCode,
  termsEvidence: evidence,
  graduateStatistics: overview.statistics,
  terms: [
    for (final term in overview.terms)
      GradeTermRead(
        code: term.termCode,
        name: term.termName,
        result: ReadResult<GradeData>(
          data: GradeData(
            termCode: term.termCode,
            grades: overview.grades
                .where((g) => g.termCode == term.termCode)
                .toList(growable: false),
            statistics: term.statistics,
          ),
          resolvedRoute: route,
          evidence: evidence,
        ),
      ),
  ],
);

String? gradeCurrentTermCode(Iterable<FeatureDetail> details) {
  final selected = details
      .map((detail) => detail.presentation)
      .whereType<TermPresentation>()
      .where((term) => term.selected && term.code.trim().isNotEmpty)
      .toList(growable: false);
  return selected.length == 1 ? selected.single.code : null;
}
