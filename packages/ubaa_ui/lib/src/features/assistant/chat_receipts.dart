part of 'chat_task.dart';

class LedgerCard extends StatefulWidget {
  const LedgerCard(this.receipt, {required this.enabled, super.key});
  final AiLedgerReceipt receipt;
  final bool enabled;
  @override
  State<LedgerCard> createState() => _LedgerCardState();
}

class _LedgerCardState extends State<LedgerCard> {
  AiLedgerReceipt? checked;
  bool checking = false, unresolved = false;
  Future<void> check() async {
    setState(() => checking = true);
    AiLedgerReceipt? result;
    try {
      result = await widget.receipt.check?.call((category) async {
        if (!mounted) return false;
        return await showDialog<bool>(
              context: context,
              builder: (dialog) => AlertDialog(
                title: Text('允许只读核对${category.label}？'),
                content: const Text('仅本次读取业务状态，不重新提交，也不请求模型。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: const Text('不允许'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: const Text('仅本次'),
                  ),
                ],
              ),
            ) ??
            false;
      });
    } on Exception {
      result = null;
    }
    if (mounted)
      setState(() {
        checking = false;
        unresolved = result == null;
        checked = result ?? checked;
      });
  }

  @override
  Widget build(BuildContext context) {
    final item = checked ?? widget.receipt;
    final label = switch (item.state) {
      AiLedgerState.verified => '已核实生效',
      AiLedgerState.pendingApproval => '已提交，等待审核',
      AiLedgerState.rejected => '未通过',
      AiLedgerState.notSent => '未发送',
      AiLedgerState.declined => '已拒绝办理',
      AiLedgerState.prepared => '等待确认',
      AiLedgerState.unknown || AiLedgerState.possiblySent => '结果未知，请勿重复提交',
    };
    return Card.outlined(
      color: item.attention
          ? Theme.of(context).colorScheme.errorContainer
          : null,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '执行回执 · $label',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                ChatCopy('卡片摘要', () => '执行回执 · $label'),
              ],
            ),
            Text(item.target),
            if (item.reason case final reason?) Text(reason),
            if (unresolved) const Text('尚未核实，请到原业务页查看。'),
            if (item.attention || item.state == AiLedgerState.pendingApproval)
              TextButton(
                onPressed: widget.enabled && !checking && item.check != null
                    ? check
                    : null,
                child: Text(checking ? '核对中…' : '只读核对'),
              ),
          ],
        ),
      ),
    );
  }
}

Widget _meter(AiTaskUsage usage, Duration elapsed) => ExpansionTile(
  tilePadding: EdgeInsets.zero,
  title: const Text('本轮用量'),
  children: [
    Align(
      alignment: Alignment.centerLeft,
      child: Text(
        [
          '模型请求 ${usage.requests} 次 · 工具调用 ${usage.tools} 次',
          if (usage.inputTokens case final count?) '输入 $count Token',
          if (usage.outputTokens case final count?) '输出 $count Token',
          '本轮用时 ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)} 秒（含等待操作）',
        ].join('\n'),
      ),
    ),
  ],
);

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
  if (task.inFlight || task.ledger.values.any((item) => item.attention))
    return '已停止等待，办理结果待核对。';
  return task.blocksReplay ? '已停止后续步骤，已返回的结果见上方。' : '已停止，未提交。';
}
