import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../common/error_card.dart' show uiErrorDetailsAction;

import '../common/feedback_notice.dart';

export '../common/feedback_notice.dart' show UbaaFeedbackKind;

/// 全应用的短暂操作反馈；页面错误和需要确认的操作保留在原上下文。
class UbaaFeedback {
  const UbaaFeedback._();

  static void showActionResult(
    BuildContext context,
    ActionResult result, {
    UiError? error,
  }) => show(
    context,
    result.message,
    error: error,
    kind: result.success ? UbaaFeedbackKind.success : UbaaFeedbackKind.error,
  );

  static void show(
    BuildContext context,
    String message, {
    UbaaFeedbackKind kind = UbaaFeedbackKind.info,
    UiError? error,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      showOn(
        messenger,
        message,
        kind: kind,
        onDetails: uiErrorDetailsAction(context, error),
      );
    }
  }

  static String writeFailure(Object error, String fallback, bool attempted) =>
      switch (error) {
        UiError(:final code, :final message)
            when code != UbaaErrorCode.outcomeUnknown =>
          message,
        _ when attempted => '结果未确认，请刷新后查看，勿重复提交',
        _ => fallback,
      };

  static void showWarning(
    BuildContext context,
    String message,
    Object? error,
  ) => show(
    context,
    message,
    kind: UbaaFeedbackKind.warning,
    error: error is UiError ? error : null,
  );

  static void showError(BuildContext context, String message, Object? error) =>
      show(
        context,
        message,
        kind: UbaaFeedbackKind.error,
        error: error is UiError ? error : null,
      );

  static void showOn(
    ScaffoldMessengerState messenger,
    String message, {
    UbaaFeedbackKind kind = UbaaFeedbackKind.info,
    VoidCallback? onDetails,
  }) => uiShowFeedbackNotice(
    messenger,
    message,
    kind: kind,
    onDetails: onDetails,
  );
}
