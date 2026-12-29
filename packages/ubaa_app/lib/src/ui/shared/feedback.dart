import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../common/error_card.dart'
    show uiErrorDetailsAction, UiDiagnosticsScope;

import '../common/feedback_notice.dart';

export '../common/feedback_notice.dart'
    show UbaaFeedbackKind, UbaaTopFeedbackHost;

/// 全应用的短暂操作反馈；页面错误和需要确认的操作保留在原上下文。
class UbaaFeedback {
  const UbaaFeedback._();

  static void markReadback(
    BuildContext context,
    WriteOperation write,
    Object? read,
    UiError? original,
  ) {
    if (read is UiError && read.issueId != null) {
      context
          .getInheritedWidgetOfExactType<UiDiagnosticsScope>()
          ?.issues
          ?.markReadback(write, read, original);
    }
  }

  static void showActionResult(
    BuildContext context,
    ActionResult result, {
    UiError? error,
  }) => show(
    context,
    (error ?? result.issue)?.action == UiErrorAction.verify
        ? (error ?? result.issue)!.message
        : result.success && result.issue != null
        ? '${result.operation.title}已成功，当前状态未更新，请刷新查看'
        : result.message,
    error: error ?? result.issue,
    kind: result.success && result.issue != null
        ? UbaaFeedbackKind.warning
        : result.success
        ? UbaaFeedbackKind.success
        : UbaaFeedbackKind.error,
  );

  static void show(
    BuildContext context,
    String message, {
    UbaaFeedbackKind kind = UbaaFeedbackKind.info,
    UiError? error,
  }) {
    final persistent =
        error?.action == UiErrorAction.verify ||
        error?.action == UiErrorAction.update;
    final onDetails = uiErrorDetailsAction(context, error);
    if (!persistent &&
        UbaaTopFeedbackHost.tryShow(
          context,
          message,
          kind: kind,
          onDetails: onDetails,
        )) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      showOn(
        messenger,
        message,
        kind: kind,
        onDetails: onDetails,
        error: error,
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
        error: switch (error) {
          UiError value => value,
          AiException(:final issueId?) => UiError(
            code: UbaaErrorCode.upstreamUnavailable,
            kind: UbaaErrorKind.internal,
            title: '助手请求失败',
            message: message,
            issueId: issueId,
          ),
          _ => null,
        },
      );

  static void showOn(
    ScaffoldMessengerState messenger,
    String message, {
    UbaaFeedbackKind kind = UbaaFeedbackKind.info,
    VoidCallback? onDetails,
    UiError? error,
  }) => uiShowFeedbackNotice(
    messenger,
    message,
    kind: kind,
    persistent:
        error?.action == UiErrorAction.verify ||
        error?.action == UiErrorAction.update,
    onDetails: onDetails,
  );
}
