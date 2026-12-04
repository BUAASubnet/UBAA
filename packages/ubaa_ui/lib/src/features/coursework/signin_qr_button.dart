import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart'
    show SigninPhase, UbaaErrorCode, UiError;

import '../../common/tag.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/feedback.dart';

class SigninQrButton extends StatefulWidget {
  const SigninQrButton({
    super.key,
    required this.phase,
    this.onOpen,
    this.onScan,
  });

  final SigninPhase phase;
  final VoidCallback? onOpen;
  final Future<bool> Function(Future<bool> Function() confirmMismatch)? onScan;

  @override
  State<SigninQrButton> createState() => _SigninQrButtonState();
}

class _SigninQrButtonState extends State<SigninQrButton> {
  bool _scanning = false;

  Future<void> _scan() async {
    final scan = widget.onScan;
    if (_scanning || scan == null || widget.phase != SigninPhase.open) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    setState(() => _scanning = true);
    try {
      final done = await scan(() async {
        if (!mounted) return false;
        return uiConfirmIrreversible(
          context,
          title: '确认签到课程',
          message: '该二维码对应另一门课程。仍要为二维码对应的课程签到吗？',
          action: '仍要签到',
        );
      });
      if (done && messenger != null && messenger.mounted) {
        UbaaFeedback.showOn(messenger, '签到成功', kind: UbaaFeedbackKind.success);
      }
    } catch (error) {
      if (messenger != null && messenger.mounted) {
        UbaaFeedback.showOn(
          messenger,
          error is UiError ? error.message : '扫码签到失败',
          kind: error is UiError && error.code == UbaaErrorCode.outcomeUnknown
              ? UbaaFeedbackKind.warning
              : UbaaFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Widget _primaryButton(BuildContext context) {
    final canTap = widget.phase == SigninPhase.open && widget.onScan != null;
    final enabled = canTap && !_scanning;
    final isUpcoming = widget.phase == SigninPhase.upcoming;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return FilledButton(
      onPressed: enabled ? _scan : null,
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 34),
        fixedSize: const Size.fromHeight(34),
        padding: EdgeInsets.symmetric(horizontal: enabled ? 14 : 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: const StadiumBorder(),
        disabledBackgroundColor: _scanning
            ? colors.primary
            : colors.surfaceContainerHighest.withValues(alpha: 0.55),
        disabledForegroundColor: _scanning
            ? colors.onPrimary
            : colors.onSurfaceVariant.withValues(alpha: 0.75),
        side: enabled || _scanning
            ? null
            : BorderSide(color: colors.outlineVariant.withValues(alpha: 0.65)),
        textStyle: theme.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Opacity(
            opacity: _scanning ? 0 : 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isUpcoming
                      ? Icons.schedule_rounded
                      : Icons.qr_code_scanner_rounded,
                  size: 15,
                ),
                const SizedBox(width: 5),
                const Text('上课'),
              ],
            ),
          ),
          if (_scanning)
            SizedBox.square(
              dimension: 15,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: colors.onPrimary,
                semanticsLabel: '签到处理中',
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final phase = widget.phase;
    final colors = Theme.of(context).colorScheme;
    final qr = phase.canOpenQr && widget.onOpen != null
        ? Semantics(
            label: '上课二维码',
            child: IconButton.filledTonal(
              onPressed: _scanning ? null : widget.onOpen,
              tooltip: '上课二维码',
              style: IconButton.styleFrom(
                fixedSize: const Size(34, 34),
                minimumSize: const Size(34, 34),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.compact,
                shape: const StadiumBorder(),
                backgroundColor: colors.primaryContainer.withValues(
                  alpha: 0.72,
                ),
                foregroundColor: colors.onPrimaryContainer,
              ),
              icon: const Icon(Icons.qr_code_2_rounded, size: 18),
            ),
          )
        : null;
    return switch (phase) {
      SigninPhase.open => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (qr != null) ...[qr, const SizedBox(width: 6)],
          _primaryButton(context),
        ],
      ),
      SigninPhase.completedOpen when qr != null => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const UiTag('已签到', tone: UiTagTone.primary),
          const SizedBox(width: 6),
          qr,
        ],
      ),
      SigninPhase.completed ||
      SigninPhase.completedOpen => const UiTag('已签到', tone: UiTagTone.primary),
      SigninPhase.upcoming => Tooltip(
        message: '上课前 10 分钟开放',
        child: _primaryButton(context),
      ),
      SigninPhase.ended => const UiTag('未签到'),
      SigninPhase.unknown => _primaryButton(context),
    };
  }
}
