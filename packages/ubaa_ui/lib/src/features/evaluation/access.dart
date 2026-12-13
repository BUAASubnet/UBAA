import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart';

/// 宿主提供的评教提交能力。
final class EvaluationDetailAccess {
  const EvaluationDetailAccess({this.submit});

  final EvaluationSubmitExecutor? submit;

  /// 批次回执和异常共用核对提示，保留宿主记录的诊断编号。
  EvaluationSubmitExecutor? get submitWithFeedback {
    final execute = submit;
    if (execute == null) return null;
    return (targets) async {
      final ActionResult result;
      try {
        result = await execute(targets);
      } on UiError catch (issue) {
        if (issue.action != UiErrorAction.verify) rethrow;
        return ActionResult(
          operation: WriteOperation.evaluationSubmitCourses,
          success: false,
          message: issue.message,
          issue: issue,
        );
      }
      final batch = result.evaluationResult;
      if (batch == null || !batch.outcomeUnknown) return result;
      final message = batch.items
          .where(
            (item) => item.outcome == EvaluationCourseOutcome.outcomeUnknown,
          )
          .firstOrNull
          ?.message;
      final issue = result.issue;
      if (issue != null && issue.action == UiErrorAction.verify) {
        return result.withIssue(issue.withPresentation(message: message));
      }
      return result.withIssue(
        UiError(
          code: UbaaErrorCode.outcomeUnknown,
          title: '结果待核对',
          message: message ?? '评教结果未确认，请刷新课程后核对，勿重复提交',
        ),
      );
    };
  }
}
