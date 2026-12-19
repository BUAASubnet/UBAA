part of 'chat_task.dart';

class LedgerCard extends StatelessWidget {
  const LedgerCard(this.item, {super.key});
  final AiLedgerReceipt item;

  @override
  Widget build(BuildContext context) {
    final label = switch (item.state) {
      AiLedgerState.succeeded => '已核实生效',
      AiLedgerState.failed => '办理失败',
      AiLedgerState.declined => '已拒绝办理',
      AiLedgerState.uncertain => '结果未知，请勿重复提交，可前往原页或通过查询确认',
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
