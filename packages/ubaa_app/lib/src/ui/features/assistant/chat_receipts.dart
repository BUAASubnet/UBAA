part of 'chat_task.dart';

String _receiptHeader(String status, String actionLabel) {
  final action = actionLabel.trim();
  return action.isEmpty ? status : '$status · $action';
}

class LedgerCard extends StatelessWidget {
  const LedgerCard(this.item, {this.softened = false, super.key});
  final AiLedgerReceipt item;
  final bool softened;

  @override
  Widget build(BuildContext context) {
    final mailCopy = item.mailStatus == null
        ? null
        : mailSendStatusCopy(item.mailStatus!);
    final label =
        mailCopy?.label ??
        switch (item.state) {
          AiLedgerState.succeeded => '已核实生效',
          AiLedgerState.failed => '办理失败',
          AiLedgerState.declined => '已取消办理',
          AiLedgerState.uncertain => '结果未知，请勿重复提交，可前往原页或通过查询确认',
        };
    final heading = '执行回执 · ${_receiptHeader(label, item.actionLabel)}';
    final detailReason = [
      if (mailCopy != null && mailCopy.isWarning) mailCopy.detail,
      if (item.reason case final reason? when reason.trim().isNotEmpty) reason,
    ].join('\n');
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    if (softened && item.state == AiLedgerState.failed) {
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
        decoration: BoxDecoration(
          color: colors.surfaceContainerLow,
          borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
          border: Border.all(
            color: colors.outlineVariant.withValues(alpha: .55),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _receiptHeader(label, item.actionLabel),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    item.target,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  if (item.reason case final reason?
                      when reason.trim().isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      reason,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }
    final (icon, tint) = switch (item.mailStatus) {
      MailSendStatus.sent => (Icons.check_circle_outline, colors.primary),
      MailSendStatus.sentWithoutSavedCopy => (
        Icons.info_outline,
        UbaaTheme.warning(colors),
      ),
      MailSendStatus.sentCopyUncertain => (
        Icons.warning_amber_rounded,
        UbaaTheme.warning(colors),
      ),
      MailSendStatus.outcomeUnknown => (
        Icons.warning_amber_rounded,
        colors.onErrorContainer,
      ),
      null => switch (item.state) {
        AiLedgerState.succeeded => (Icons.check_circle_outline, colors.primary),
        AiLedgerState.failed => (Icons.error_outline, colors.error),
        AiLedgerState.declined => (
          Icons.cancel_outlined,
          colors.onSurfaceVariant,
        ),
        AiLedgerState.uncertain => (
          Icons.warning_amber_rounded,
          colors.onErrorContainer,
        ),
      },
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: tint.withValues(alpha: .28)),
      ),
      color: item.attention
          ? colors.errorContainer
          : colors.surfaceContainerLow,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: tint, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    heading,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: item.attention
                          ? colors.onErrorContainer
                          : colors.onSurface,
                    ),
                  ),
                ),
                ChatCopy('卡片摘要', () => heading),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              item.target,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: item.attention
                    ? colors.onErrorContainer
                    : colors.onSurface,
                height: 1.4,
              ),
            ),
            if (detailReason.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                detailReason,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: item.attention
                      ? colors.onErrorContainer
                      : colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _progress(ChatTaskView task) => switch (task.phase) {
  AiTaskPhase.running => '正在处理…',
  AiTaskPhase.user => '正在准备选项…',
  AiTaskPhase.authentication => '等待登录…',
  AiTaskPhase.host => '正在查询和核实资料…',
  AiTaskPhase.executing => '正在提交，请勿重复操作…',
  AiTaskPhase.checking => '正在核对办理结果…',
  AiTaskPhase.finished => '正在整理结果…',
};

String _stopped(ChatTaskView task) {
  if (task.inFlight || task.ledger.values.any((item) => item.attention)) {
    return '已停止等待，办理结果待核对。';
  }
  return task.blocksReplay ? '已停止后续步骤，已返回的结果见上方。' : '已停止，未提交。';
}
