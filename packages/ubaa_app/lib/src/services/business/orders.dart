part of 'job.dart';

extension BusinessOrders on BusinessJob {
  Future<String?> _evaluationStatus(FeatureDetail row) async {
    final fresh = await read(CoreSlotId.evaluation);
    final original = row.presentation;
    if (original is! EvaluationCoursePresentation || original.courseId.isEmpty)
      return null;
    final status = fresh.details
        .where(
          (item) => item.title == row.title && item.subtitle == row.subtitle,
        )
        .map((item) => item.presentation)
        .whereType<EvaluationCoursePresentation>()
        .where((p) => p.courseId == original.courseId)
        .singleOrNull;
    if (status == null) return null;
    return '${row.title}当前显示${status.isEvaluated ? '已评' : '待评'}。';
  }

  Future<List<BusinessChoice>> evaluation() async {
    final data = await read(CoreSlotId.evaluation);
    final result = <BusinessChoice>[];
    for (final row in data.details) {
      final facts = {
        TargetField.name: row.title,
        TargetField.course: row.title,
        TargetField.teacher: row.subtitle,
        if (row.presentation case EvaluationCoursePresentation(:final courseId))
          TargetField.number: courseId,
      };
      final action = row.action<EvaluationSubmitAction>();
      final presentation = row.presentation;
      if (presentation is EvaluationCoursePresentation &&
          presentation.isEvaluated)
        continue;
      if (action == null ||
          !action.hasCanonicalTarget ||
          row.title.trim().isEmpty) {
        continue;
      }
      final target = action.target!;
      result.add(
        BusinessChoice(
          (target.selectionKey, data.resolvedRoute),
          businessLabel([row.title, row.subtitle, '评教提交后不可修改']),
          (_) async {
            final res = await writes.evaluationSubmitCourses([target]);
            final batch = res.evaluationResult;
            if (res.operation != WriteOperation.evaluationSubmitCourses ||
                batch == null ||
                batch.items.length != 1 ||
                batch.items.single.target.selectionKey != target.selectionKey ||
                batch.outcomeUnknown) {
              outcome = AiPhase.unknown;
              return businessUnknown;
            }
            outcome = switch (batch.items.single.outcome) {
              EvaluationCourseOutcome.success =>
                res.success && batch.success
                    ? AiPhase.applied
                    : AiPhase.unknown,
              EvaluationCourseOutcome.failure => AiPhase.failed,
              EvaluationCourseOutcome.unattempted => AiPhase.skipped,
              EvaluationCourseOutcome.outcomeUnknown => AiPhase.unknown,
            };
            if (outcome == AiPhase.unknown) return businessUnknown;
            if (batch.stoppedForUpdate && await current()) {
              outcome = AiPhase.skipped;
            }
            return batch.items.single.message;
          },
          facts: facts,
          verify: () => _evaluationStatus(row),
        ),
      );
    }
    return result;
  }
}
