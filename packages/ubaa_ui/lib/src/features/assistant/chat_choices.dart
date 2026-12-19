part of 'chat_task.dart';

extension _InlineChoices on ChatTaskPanel {
  Widget _question(AiChatTurn turn, AiTaskEvent step) {
    void answer(VoidCallback reply) => onAnswer(step, reply);
    switch (step) {
      case AiTaskApproval():
        return _inlineCard('请确认${step.operation}', [
          SelectionArea(child: Text(step.target)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => answer(() => step.respond(true)),
                child: Text(step.accept),
              ),
              TextButton(
                onPressed: () => answer(() => step.respond(false)),
                child: Text(step.reject),
              ),
            ],
          ),
        ]);
      case AiTaskAuthentication():
        return _inlineCard('需要重新登录', [
          Text(turn.task!.blocksReplay ? '登录后只核对已经提交的操作。' : '登录后将重新核实本轮条件。'),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                onPressed: () => answer(() => onLogin(step)),
                child: const Text('重新登录'),
              ),
              TextButton(
                onPressed: () => answer(step.cancel),
                child: const Text('放弃'),
              ),
            ],
          ),
        ]);
      case AiReasoningDelta() ||
          AiReadCard() ||
          AiTextReset() ||
          AiLedgerReceipt() ||
          AiTaskProgress() ||
          AiToolStep() ||
          AiTaskUsage() ||
          AiTaskFinished():
        return const SizedBox.shrink();
    }
  }
}
