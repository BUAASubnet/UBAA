part of 'chat_task.dart';

extension _InlineChoices on ChatTaskPanel {
  String _permissionText(AiTaskPermission step, AiModelProfile profile) {
    final service = '${profile.name}（${Uri.parse(profile.baseUrl).host}）';
    return step.category.sensitive
        ? '此项属于敏感个人资料。同意后仅将本轮所需的脱敏业务事实提供给 $service，不含密码、令牌或强身份标识。'
        : '同意后将本轮所需的脱敏${step.category.label}业务事实提供给 $service。';
  }

  Widget _permission(AiChatTurn turn, AiTaskPermission step) {
    final profile = turn.profile;
    void choose(AiTaskPermissionChoice value) =>
        onAnswer(step, () => step.respond(value));
    return _inlineCard('允许使用${step.category.label}？', [
      Text(_permissionText(step, profile)),
      const Text('“仅本次”仅用于当前任务且不保留历史明细；“始终允许”可在模型服务中随时撤销。'),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: () => choose(AiTaskPermissionChoice.once),
            child: const Text('仅本次'),
          ),
          OutlinedButton(
            onPressed: () => choose(AiTaskPermissionChoice.always),
            child: const Text('始终允许'),
          ),
          TextButton(
            onPressed: () => choose(AiTaskPermissionChoice.deny),
            child: const Text('不允许'),
          ),
        ],
      ),
    ]);
  }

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
      case AiTaskPermission():
        return _permission(turn, step);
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
          AiTaskPermissionSaved() ||
          AiTaskUsage() ||
          AiTaskFinished():
        return const SizedBox.shrink();
    }
  }
}
