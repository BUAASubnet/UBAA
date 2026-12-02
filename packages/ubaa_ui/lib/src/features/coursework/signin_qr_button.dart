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

  Widget _primaryButton() => FilledButton(
    onPressed:
        widget.phase == SigninPhase.open && !_scanning && widget.onScan != null
        ? _scan
        : null,
    style: FilledButton.styleFrom(
      minimumSize: const Size(52, 40),
      padding: const EdgeInsets.symmetric(horizontal: 12),
    ),
    child: Stack(
      alignment: Alignment.center,
      children: [
        Opacity(opacity: _scanning ? 0 : 1, child: const Text('上课')),
        if (_scanning)
          const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: '签到处理中',
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final phase = widget.phase;
    final qr = phase.canOpenQr && widget.onOpen != null
        ? Semantics(
            label: '上课二维码',
            child: IconButton.filledTonal(
              onPressed: _scanning ? null : widget.onOpen,
              tooltip: '上课二维码',
              icon: const Icon(Icons.qr_code_2_rounded),
            ),
          )
        : null;
    return switch (phase) {
      SigninPhase.open => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (qr != null) ...[qr, const SizedBox(width: 4)],
          _primaryButton(),
        ],
      ),
      SigninPhase.completedOpen when qr != null => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const UiTag('已签到', tone: UiTagTone.primary),
          const SizedBox(width: 4),
          qr,
        ],
      ),
      SigninPhase.completed ||
      SigninPhase.completedOpen => const UiTag('已签到', tone: UiTagTone.primary),
      SigninPhase.upcoming => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _primaryButton(),
          Text(
            '上课前 10 分钟开放',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      SigninPhase.ended => const UiTag('未签到'),
      SigninPhase.unknown => _primaryButton(),
    };
  }
}
