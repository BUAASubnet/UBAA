part of 'chat_task.dart';

String _actionName(AiTaskAction kind) => switch (kind) {
  AiTaskAction.renew => '续借',
  AiTaskAction.reserve => '预约',
  AiTaskAction.todo => '创建待办',
  AiTaskAction.event => '创建日程',
};

String? _target(ChatTaskView task, AiTaskConfirmation action) {
  switch (action.kind) {
    case AiTaskAction.event || AiTaskAction.todo:
      final content = action.content;
      return content == null ? null : _agendaDetails(content);
    case AiTaskAction.renew || AiTaskAction.reserve:
      final row = task.row(action.reference);
      if (row == null) return null;
      return [
        row.title,
        _rowDetails(row, loan: action.kind == AiTaskAction.renew),
      ].where((part) => part.isNotEmpty).join('\n');
  }
}

extension _InlineChoices on ChatTaskPanel {
  String _permissionText(AiTaskPermission step, AiModelProfile profile) {
    final service = '${profile.name}（${Uri.parse(profile.baseUrl).host}）';
    if (step.summaryOnly) {
      if (step.category == AiDataCategory.assignments) {
        return '本轮可向 $service 发送作业条数、读取状态及分析所需的截止时间和标题，不发送作业正文。';
      }
      if (step.category == AiDataCategory.classrooms) {
        return '将本次空教室、校区和可用时段发送给 $service，仅供本轮继续判断。';
      }
      return '将本页显示条数和读取状态发送给 $service，仅供本轮继续判断。不发送清单内容。';
    }
    return aiTaskSummaries.contains(step.category)
        ? '将本次所需资料发送给 $service。'
        : '资料仅在本机展示，不会把清单内容交给模型。';
  }

  Widget _permission(AiChatTurn turn, AiTaskPermission step) {
    final profile = turn.profile;
    void choose(AiTaskPermissionChoice value) =>
        onAnswer(step, () => step.respond(value));
    return _inlineCard('允许使用${step.category.label}？', [
      Text(_permissionText(step, profile)),
      if (!step.summaryOnly) const Text('始终允许会记住这项选择，可在模型服务中撤销。'),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            onPressed: () => choose(AiTaskPermissionChoice.once),
            child: const Text('仅本次'),
          ),
          if (!step.summaryOnly)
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
          Wrap(
            children: [
              if (selection.page > 1)
                TextButton(
                  onPressed: () => pick(AiBusinessSelection.previousPage),
                  child: const Text('上一页'),
                ),
              if (selection.hasMore)
                TextButton(
                  onPressed: () => pick(AiBusinessSelection.nextPage),
                  child: const Text('下一页'),
                ),
              TextButton(
                onPressed: () => pick(null),
                child: const Text('取消选择'),
              ),
            ],
          ),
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
      case AiTaskSelection():
        return _chooseTarget(turn.task!, step);
      case AiTaskConfirmation():
        return _confirmAction(turn, step);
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
      case AiTaskProgress() ||
          AiTaskDelivery() ||
          AiTaskReceipt() ||
          AiTaskPermissionSaved() ||
          AiTaskUsage() ||
          AiTaskFinished():
        return const SizedBox.shrink();
    }
  }

  Widget _chooseTarget(ChatTaskView task, AiTaskSelection step) {
    void choose(String? ref) => onAnswer(step, () => step.respond(ref));
    final options = [
      for (final ref in step.choices)
        if (task.row(ref) case final item?)
          ActionChip(
            label: Text(
              [
                item.title,
                _rowDetails(
                  item,
                  loan: task.delivery!.summary.loans.containsKey(ref),
                ),
              ].where((part) => part.isNotEmpty).join('\n'),
            ),
            onPressed: () => choose(ref),
          ),
    ];
    return _inlineCard('请选择一项', [
      if (options.isEmpty)
        const Text('候选项已失效，请取消后重新查询。')
      else
        Wrap(spacing: 8, runSpacing: 4, children: options),
      TextButton(onPressed: () => choose(null), child: const Text('取消选择')),
    ]);
  }

  Widget _confirmAction(AiChatTurn turn, AiTaskConfirmation step) {
    final name = _actionName(step.kind);
    final target = _target(turn.task!, step);
    void reply(bool accepted) => onAnswer(step, () => step.respond(accepted));
    final effect = switch (step.kind) {
      AiTaskAction.renew => '1 本 · 核实资格后提交续借。生效后会更新应还日并消耗一次续借机会，无法撤销。',
      AiTaskAction.reserve => '1 笔 · 核对预约表和实际时段后提交。预约成立后将占用所选时段。',
      AiTaskAction.todo => '1 项 · 新增到本机待办。',
      AiTaskAction.event => '1 项 · 新增到本机日程。',
    };
    return _inlineCard('请确认$name', [
      if (target != null) ...[
        Text(target),
        Text(effect),
      ] else
        const Text('无法核对本轮目标，请取消后重新查询。'),
      Wrap(
        spacing: 8,
        children: [
          if (target != null)
            FilledButton(onPressed: () => reply(true), child: Text('确认$name')),
          TextButton(onPressed: () => reply(false), child: const Text('不办理')),
        ],
      ),
    ]);
  }
}
