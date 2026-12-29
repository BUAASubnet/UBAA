import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'scope_boundary.dart';

/// 桌面三个入口共用同一资料，确认前说明影响范围。
String accountConfirmation(BuildContext context, String message) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => '$message\n\n此操作也会影响使用同一资料目录的 CLI 和 MCP。',
      _ => message,
    };

/// 危险操作（删除、清除、退选、取消预约）的确认按钮统一使用错误色。
ButtonStyle uiDangerButtonStyle(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  return FilledButton.styleFrom(
    backgroundColor: colors.error,
    foregroundColor: colors.onError,
  );
}

/// 不可撤销的写操作先用系统弹窗确认；其余操作点击即提交。
///
/// [danger] 为 true 时确认按钮用错误色；[dismiss] 默认「取消」，
/// 操作本身就是「取消预约」一类时传入「保留」等不会混淆的说法。
Future<bool> uiConfirmIrreversible(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool danger = false,
  bool scrollable = false,
  String dismiss = '取消',
  ValueListenable<int>? generation,
  Widget Function(Widget)? boundary,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) {
        final dialog = AlertDialog(
          scrollable: scrollable,
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(dismiss),
            ),
            FilledButton(
              style: danger ? uiDangerButtonStyle(context) : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(action),
            ),
          ],
        );
        final wrapped = UiScopeBoundary.wrap(generation, dialog);
        return boundary == null ? wrapped : boundary(wrapped);
      },
    ) ==
    true;

/// 取消预约类确认：错误色「确认取消」，关闭按钮为「保留预约」以免与操作混淆。
Future<bool> uiConfirmCancelReservation(
  BuildContext context, {
  required String title,
  required String message,
}) => uiConfirmIrreversible(
  context,
  title: title,
  message: message,
  action: '确认取消',
  danger: true,
  dismiss: '保留预约',
);
