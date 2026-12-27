import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/confirmation.dart';
import '../../shared/feedback.dart';

/// 博雅选退课写操作与复核协调器，独立于导航层运行。
class BykcWriteCoordinator {
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
  }

  Future<void> run({
    required BuildContext context,
    required WriteOperation operation,
    required int courseId,
    required bool writeBusy,
    required bool writesEnabled,
    required Future<ActionResult> Function(WriteOperation, int)? execute,
    required Future<bool> Function()? refreshAfterWrite,
    required ValueChanged<(WriteOperation, int)?> setActive,
    required bool Function() isAlive,
  }) async {
    if (writeBusy ||
        !writesEnabled ||
        execute == null ||
        courseId <= 0 ||
        !const {
          WriteOperation.bykcSelectCourse,
          WriteOperation.bykcDeselectCourse,
        }.contains(operation)) {
      return;
    }
    if (operation == WriteOperation.bykcDeselectCourse &&
        !await uiConfirmIrreversible(
          context,
          title: '退选这门课程？',
          message: '退选后名额可能被他人选走，无法保证再次选上。',
          action: '确认退选',
          danger: true,
        )) {
      return;
    }
    if (!isAlive() || !context.mounted) return;
    _cancelled = false;
    var attempted = false;
    ActionResult? result;
    String? failure;
    Object? failureDetails;
    setActive((operation, courseId));
    try {
      attempted = true;
      result = await execute(operation, courseId);
    } on Object catch (error) {
      if (isAlive()) {
        failure = UbaaFeedback.writeFailure(error, '提交失败，请刷新后重试', attempted);
        failureDetails = error;
      }
    } finally {
      try {
        if (isAlive() && !_cancelled) {
          final shouldRefresh =
              attempted &&
              (result?.success == true ||
                  failureDetails is UiError &&
                      failureDetails.action == UiErrorAction.verify);
          final refreshed = !shouldRefresh
              ? true
              : await (refreshAfterWrite?.call() ?? Future<bool>.value(true));
          if (isAlive() && !_cancelled && context.mounted) {
            if (failure != null) {
              UbaaFeedback.showWarning(context, failure, failureDetails);
            } else if (result != null) {
              final label = operation == WriteOperation.bykcSelectCourse
                  ? '选课'
                  : '退选';
              UbaaFeedback.show(
                context,
                result.success
                    ? (refreshed ? '$label成功' : '$label成功，列表暂未更新')
                    : result.message,
                error: result.issue,
                kind: result.success && refreshed
                    ? UbaaFeedbackKind.success
                    : result.success
                    ? UbaaFeedbackKind.warning
                    : UbaaFeedbackKind.error,
              );
            }
          }
        }
      } on Object {
        if (isAlive() && !_cancelled && context.mounted) {
          UbaaFeedback.show(
            context,
            '列表暂未更新，请刷新后查看',
            kind: UbaaFeedbackKind.warning,
          );
        }
      } finally {
        if (isAlive()) setActive(null);
      }
    }
  }
}
