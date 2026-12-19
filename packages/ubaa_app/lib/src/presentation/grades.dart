import 'package:ubaa_domain/ubaa_domain.dart';

bool gradeMatchesView(GradeRecord grade, FeatureQueryView view) {
  final scored = grade.score?.trim().isNotEmpty ?? false;
  if (view == FeatureQueryView.gradesScored) return scored;
  if (view == FeatureQueryView.gradesMissing) return !scored;
  return true;
}

/// 单次读取与已缓存学期使用同一白名单投影，不从兼容字段反解析成绩。
FeatureResult projectGrades(
  GradesTermOverview overview,
  FeatureQueryView view,
  ConnectionMode? route, {
  DataEvidence? evidence,
}) {
  final grades = overview.grades
      .where((item) => gradeMatchesView(item, view))
      .toList(growable: false);
  final label = switch (view) {
    FeatureQueryView.gradesScored => '门已出成绩课程',
    FeatureQueryView.gradesMissing => '门待出成绩课程',
    _ => '门课程成绩',
  };
  return grades.isEmpty
      ? FeatureResult.empty(
          overview: overview,
          resolvedRoute: route,
          evidence: evidence,
        )
      : FeatureResult.success(
          summary: '${grades.length}$label',
          overview: overview,
          evidence: evidence,
          resolvedRoute: route,
          details: List.unmodifiable(
            grades.map(
              (item) => FeatureDetail(
                title: item.courseName ?? item.courseCode ?? '课程',
                subtitle: item.courseCode,
                presentation: GradePresentation(item),
                fields: List.unmodifiable([
                  for (final (label, value) in <(String, String?)>[
                    ('成绩', item.score),
                    ('绩点', item.gradePoint),
                    ('学分', item.credit?.toString()),
                    ('课程属性', item.courseType),
                  ])
                    if (value?.trim().isNotEmpty == true)
                      FeatureField(label: label, value: value!.trim()),
                ]),
              ),
            ),
          ),
        );
}

GradesAggregate projectGraduateAggregate(
  GraduateGradesOverview overview,
  ConnectionMode? route, {
  DataEvidence? evidence,
  String? currentTermCode,
}) {
  return GradesAggregate(
    currentTermCode: currentTermCode,
    termsEvidence: evidence,
    coreStatistics: GradeStatistics.fromGraduate(
      overview.statistics,
      overview.grades,
    ),
    terms: [
      for (final term in overview.terms)
        GradeTermRead(
          code: term.code,
          name: term.name,
          result: projectGrades(
            GradesTermOverview(
              requestTerm: term.code,
              termCode: term.code,
              grades: overview.grades
                  .where((g) => g.termCode == term.code)
                  .toList(growable: false),
              statistics: term.statistics,
            ),
            FeatureQueryView.summary,
            route,
            evidence: evidence,
          ),
        ),
    ],
  );
}

String? gradeCurrentTermCode(Iterable<FeatureDetail> details) {
  final selected = details
      .map((detail) => detail.presentation)
      .whereType<TermPresentation>()
      .where((term) => term.selected && term.code.trim().isNotEmpty)
      .toList(growable: false);
  return selected.length == 1 ? selected.single.code : null;
}
