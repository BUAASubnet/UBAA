import 'package:flutter/foundation.dart' show immutable;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ActionEligibility,
        EvaluationCourse,
        EvaluationCoursesResponse,
        EvaluationSubmitTarget;

import '../write/actions.dart';
import '../write/models.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show EvaluationCourse, EvaluationCoursesResponse, EvaluationProgress;

/// 批量评教实时进度（由 Core 逐门推送）。
@immutable
final class EvaluationSubmitProgress {
  const EvaluationSubmitProgress({
    required this.completed,
    required this.total,
    this.currentCourse,
  });

  final int completed;
  final int total;
  final String? currentCourse;

  double? get fraction =>
      total > 0 ? (completed / total).clamp(0.0, 1.0) : null;

  @override
  bool operator ==(Object other) =>
      other is EvaluationSubmitProgress &&
      other.completed == completed &&
      other.total == total &&
      other.currentCourse == currentCourse;

  @override
  int get hashCode => Object.hash(completed, total, currentCourse);
}

EvaluationSubmitTarget? _canonicalEvaluationSubmitTarget(
  EvaluationSubmitTarget? target,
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
  return target;
}

String? _normalizedEvaluationTargetKey(EvaluationSubmitTarget? target) {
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

extension EvaluationCoursesResponseWriteX on EvaluationCoursesResponse {
  Map<String, int> get normalizedTargetCounts {
    final counts = <String, int>{};
    for (final course in courses) {
      final key = _normalizedEvaluationTargetKey(course.submitTarget);
      if (key != null) {
        counts.update(key, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    return counts;
  }
}

extension EvaluationCourseWriteX on EvaluationCourse {
  EvaluationSubmitAction submitAction({
    required bool writesEnabled,
    Map<String, int>? normalizedTargetCounts,
  }) {
    if (!writesEnabled) {
      return const EvaluationSubmitAction(
        eligibility: ActionEligibility.unknown,
        target: null,
      );
    }
    final target = _canonicalEvaluationSubmitTarget(submitTarget);
    final targetKey = target?.selectionKey;
    final originalEligibility = submitEligibility;
    final uniqueTarget =
        normalizedTargetCounts == null ||
        (targetKey != null && normalizedTargetCounts[targetKey] == 1);
    final allowedIsConsistent =
        originalEligibility == ActionEligibility.allowed &&
        target != null &&
        !isEvaluated &&
        kcmc.trim().isNotEmpty &&
        bpmc.trim().isNotEmpty &&
        id == _evaluationCourseId(target) &&
        uniqueTarget;
    final eligibility = allowedIsConsistent
        ? ActionEligibility.allowed
        : originalEligibility == ActionEligibility.allowed ||
              submitTarget != null
        ? ActionEligibility.unknown
        : originalEligibility;
    return EvaluationSubmitAction(
      eligibility: eligibility,
      target: allowedIsConsistent ? target : null,
    );
  }
}
