part of 'chat_task.dart';

extension _InlineChoices on ChatTaskPanel {
  Widget _agendaReview(AiTaskAgendaReview step) {
    final view = agendaReview(
      step.before,
      step.after,
      check: step.check,
      series: step.series,
      mark: step.mark,
    );
    return _inlineCard(view.title, [
      view.content,
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: () => onAnswer(step, () => step.respond(true)),
            child: Text(view.action),
          ),
          TextButton(
            onPressed: () => onAnswer(step, () => step.respond(false)),
            child: const Text('拒绝'),
          ),
        ],
      ),
    ]);
  }

  Widget _question(AiChatTurn turn, AiTaskEvent step) {
    void answer(VoidCallback reply) => onAnswer(step, reply);
    switch (step) {
      case AiTaskAgendaReview():
        return _agendaReview(step);
      case AiTaskOptions(:final selection):
        void pick(int? index) => answer(() => step.respond(index));
        return _inlineCard(selection.operation, [
          if (selection.choices.isEmpty) const Text('本页没有可办理的项目。'),
          for (final (i, label) in selection.choices.indexed)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(label),
              onTap: () => pick(i),
              trailing: const Icon(Icons.chevron_right),
            ),
          TextButton(onPressed: () => pick(null), child: const Text('取消选择')),
        ]);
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
      case AiTextReset() ||
          AiLedgerReceipt() ||
          AiTaskProgress() ||
          AiToolStep() ||
          AiTaskUsage() ||
          AiTaskFinished():
        return const SizedBox.shrink();
    }
  }
}
