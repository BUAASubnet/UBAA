import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart' show ActionResult, UbaaErrorCode, UiError;

import '../../common/error_card.dart' show uiErrorDetailsAction;
import '../../shared/feedback.dart';
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart' show SigninScanRunner;

/// 执行扫码签到并以统一的反馈条样式展示结果或错误详情。
Future<void> runSigninScanWithFeedback(
  BuildContext context,
  Future<ActionResult?> Function() run,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final overlay = Navigator.maybeOf(context)?.overlay;
  void report(String message, UiError? error, UbaaFeedbackKind kind) {
    if (messenger == null || !messenger.mounted) return;
    UbaaFeedback.showOn(
      messenger,
      message,
      kind: kind,
      error: error,
      onDetails: overlay != null && overlay.mounted
          ? uiErrorDetailsAction(overlay.context, error)
          : null,
    );
  }

  try {
    final result = await run();
    if (result == null) return;
    final issue = result.issue;
    if (!result.success) {
      report(
        issue?.message ?? '扫码签到未完成，请刷新核对签到状态',
        issue,
        UbaaFeedbackKind.error,
      );
    } else if (issue != null) {
      report('签到已成功，课程状态暂未更新，请刷新查看。', issue, UbaaFeedbackKind.warning);
    } else {
      report('签到成功', null, UbaaFeedbackKind.success);
    }
  } on Object catch (error) {
    final issue = error is UiError ? error : null;
    report(
      issue?.message ?? '扫码签到失败',
      issue,
      issue?.code == UbaaErrorCode.outcomeUnknown
          ? UbaaFeedbackKind.warning
          : UbaaFeedbackKind.error,
    );
  }
}

/// 独立「扫码签到」入口按钮：不依赖今日课程列表是否加载成功，直接扫描并提交二维码对应的课程。
class SigninScanActionButton extends StatefulWidget {
  const SigninScanActionButton({
    super.key,
    required this.onScan,
    this.enabled = true,
  });

  final SigninScanRunner? onScan;
  final bool enabled;

  @override
  State<SigninScanActionButton> createState() => _SigninScanActionButtonState();
}

class _SigninScanActionButtonState extends State<SigninScanActionButton> {
  bool _scanning = false;

  Future<void> _scan() async {
    final scan = widget.onScan;
    if (_scanning || !widget.enabled || scan == null) return;
    setState(() => _scanning = true);
    try {
      await runSigninScanWithFeedback(
        context,
        () => scan(null, () async => true),
      );
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canTap = widget.enabled && widget.onScan != null;
    final enabled = canTap && !_scanning;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FilledButton.tonal(
      key: const ValueKey<String>('signin-standalone-scan'),
      onPressed: enabled ? _scan : null,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 40),
        fixedSize: const Size.fromHeight(40),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        ),
        disabledBackgroundColor: _scanning
            ? colors.secondaryContainer
            : colors.surfaceContainerHighest.withValues(alpha: 0.55),
        disabledForegroundColor: _scanning
            ? colors.onSecondaryContainer
            : colors.onSurfaceVariant.withValues(alpha: 0.65),
        textStyle: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Opacity(
            opacity: _scanning ? 0 : 1,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.qr_code_scanner_rounded, size: 18),
                SizedBox(width: 6),
                Text('扫码签到'),
              ],
            ),
          ),
          if (_scanning)
            SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.onSecondaryContainer,
                semanticsLabel: '签到处理中',
              ),
            ),
        ],
      ),
    );
  }
}
