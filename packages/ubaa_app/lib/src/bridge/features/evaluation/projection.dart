import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/mapping.dart'
    show bridgeActionEligibility, bridgeCompactFields, bridgeField;

FeatureResult bridgeMapEvaluationResult(
  BridgeEvaluationCoursesResponse data,
  ConnectionMode resolvedRoute,
) {
  final normalizedTargetCounts = <String, int>{};
  for (final course in data.courses) {
    final key = _normalizedEvaluationBridgeTargetKey(course.submitTarget);
    if (key != null) {
      normalizedTargetCounts.update(
        key,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
  }
  return _evaluationResult(data.progress, data.failedScopes, resolvedRoute, [
    for (final course in data.courses)
      _evaluationDetail(
        course.id,
        course.kcmc,
        course.bpmc,
        course.isEvaluated,
        action: _evaluationAction(course, normalizedTargetCounts),
      ),
  ]);
}

FeatureResult bridgeMapCachedEvaluation(
  BridgeCachedEvaluationCourses data,
  ConnectionMode route,
) => _evaluationResult(data.progress, data.failedScopes, route, [
  for (final course in data.courses)
    _evaluationDetail(course.id, course.kcmc, course.bpmc, course.isEvaluated),
]);

FeatureResult _evaluationResult(
  BridgeEvaluationProgress progress,
  List<String> failedScopes,
  ConnectionMode resolvedRoute,
  List<FeatureDetail> details,
) {
  final summary = '已评 ${progress.evaluatedCourses}/${progress.totalCourses} 门';
  if (failedScopes.isNotEmpty) {
    return FeatureResult.partial(
      error: UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '评教课程不完整',
        message: '未能核实的范围：${failedScopes.join('、')}。请刷新后重试。',
        retryable: true,
      ),
      details: details,
      summary: '已读取 ${details.length} 门',
      resolvedRoute: resolvedRoute,
    );
  }
  return FeatureResult.success(
    overview: EvaluationProgressOverview(
      totalCourses: progress.totalCourses,
      evaluatedCourses: progress.evaluatedCourses,
      pendingCourses: progress.pendingCourses,
    ),
    summary: summary,
    details: details,
    resolvedRoute: resolvedRoute,
  );
}

EvaluationSubmitAction _evaluationAction(
  BridgeEvaluationCourse course,
  Map<String, int> normalizedTargetCounts,
) {
  final target = bridgeMapEvaluationSubmitTarget(course.submitTarget);
  final targetKey = target?.selectionKey;
  final originalEligibility = bridgeActionEligibility(course.submitEligibility);
  final allowedIsConsistent =
      originalEligibility == ActionEligibility.allowed &&
      target != null &&
      !course.isEvaluated &&
      course.kcmc.trim().isNotEmpty &&
      course.bpmc.trim().isNotEmpty &&
      course.id == _evaluationCourseId(target) &&
      normalizedTargetCounts[targetKey] == 1;
  final eligibility = allowedIsConsistent
      ? ActionEligibility.allowed
      : originalEligibility == ActionEligibility.allowed ||
            course.submitTarget != null
      ? ActionEligibility.unknown
      : originalEligibility;
  return EvaluationSubmitAction(
    eligibility: eligibility,
    target: allowedIsConsistent ? target : null,
  );
}

FeatureDetail _evaluationDetail(
  String id,
  String course,
  String teacher,
  bool evaluated, {
  EvaluationSubmitAction action = const EvaluationSubmitAction(
    eligibility: ActionEligibility.unknown,
    target: null,
  ),
}) => FeatureDetail(
  presentation: EvaluationCoursePresentation(
    courseId: id,
    isEvaluated: evaluated,
  ),
  title: course.trim().isEmpty ? '未知课程' : course,
  subtitle: teacher.trim().isEmpty ? '未知教师' : teacher,
  fields: bridgeCompactFields([
    bridgeField('状态', evaluated ? '已评' : '待评'),
    bridgeField('课程 ID', id),
  ]),
  actions: [action],
);

EvaluationSubmitTarget? bridgeMapEvaluationSubmitTarget(
  BridgeEvaluationSubmitTarget? target,
) {
  if (target == null ||
      target.rwid.isEmpty ||
      target.rwid.trim() != target.rwid ||
      target.wjid.isEmpty ||
      target.wjid.trim() != target.wjid ||
      target.kcdm.isEmpty ||
      target.kcdm.trim() != target.kcdm ||
      target.bpdm == '' ||
      (target.bpdm != null && target.bpdm!.trim() != target.bpdm)) {
    return null;
  }
  return EvaluationSubmitTarget(
    rwid: target.rwid,
    wjid: target.wjid,
    kcdm: target.kcdm,
    bpdm: target.bpdm,
  );
}

String? _normalizedEvaluationBridgeTargetKey(
  BridgeEvaluationSubmitTarget? target,
) {
  if (target == null) return null;
  final rwid = target.rwid.trim();
  final wjid = target.wjid.trim();
  final kcdm = target.kcdm.trim();
  if (rwid.isEmpty || wjid.isEmpty || kcdm.isEmpty) return null;
  final bpdm = target.bpdm?.trim();
  return EvaluationSubmitTarget(
    rwid: rwid,
    wjid: wjid,
    kcdm: kcdm,
    bpdm: bpdm == null || bpdm.isEmpty ? null : bpdm,
  ).selectionKey;
}

String _evaluationCourseId(EvaluationSubmitTarget target) =>
    '${target.rwid}_${target.wjid}_${target.kcdm}_${target.bpdm ?? ''}';
