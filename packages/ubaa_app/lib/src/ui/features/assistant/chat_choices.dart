part of 'chat_task.dart';

extension _InlineChoices on ChatTaskPanel {
  Widget _question(BuildContext context, AiChatTurn turn, AiTaskEvent step) {
    void answer(VoidCallback reply) => onAnswer(step, reply);
    switch (step) {
      case AiTaskQuestion():
        return _QuestionCard(
          key: ObjectKey(step),
          step: step,
          onChoice: (value) => answer(() => step.respond(value)),
        );
      case AiTaskAuthentication():
        return _inlineCard(context, Icons.lock_outline, '需要重新登录', [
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
      case AiTaskApproval() ||
          AiReasoningDelta() ||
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

/// 统一动作卡：单卡承接待确认、就地微调、提交中与最终紧凑回执（原位变态）。
class _StatefulActionCard extends StatefulWidget {
  const _StatefulActionCard({
    required this.group,
    required this.active,
    required this.onDecide,
    required this.openOriginal,
    this.softenFailed = false,
    this.onUndoAgenda,
    super.key,
  });

  final AiActionGroup group;
  final bool active;
  final bool softenFailed;
  final void Function(
    AiTaskApproval approval,
    AiApprovalDecision decision,
    Map<int, AiApprovalEdit> edits,
  )
  onDecide;
  final VoidCallback? Function(String) openOriginal;
  final Future<bool> Function(String agendaId)? onUndoAgenda;

  @override
  State<_StatefulActionCard> createState() => _StatefulActionCardState();
}

class _StatefulActionCardState extends State<_StatefulActionCard> {
  late Set<int> _selected;
  final _edits = <int, AiApprovalEdit>{};
  final _undoing = <String>{};

  @override
  void initState() {
    super.initState();
    final count = widget.group.approval?.items.length ?? 0;
    _selected = {for (var i = 0; i < count; i++) i};
    _edits.addAll(widget.group.edits);
  }

  AiAgendaProposal _effectiveAgenda(int index, AiAgendaProposal base) {
    final edit = _edits[index];
    if (edit == null) return base;
    return AiAgendaProposal(
      action: base.action,
      isTask: base.isTask,
      title: edit.title ?? base.title,
      start: edit.start ?? base.start,
      end: edit.end == null ? base.end : (edit.end!.isEmpty ? null : edit.end),
      allDay: edit.allDay ?? base.allDay,
      courseName: edit.clearCourse ? null : base.courseName,
      note: edit.note ?? base.note,
    );
  }

  Future<void> _editAgendaItem(int index, AiAgendaProposal base) async {
    final current = _effectiveAgenda(index, base);
    final result = await showModalBottomSheet<AiApprovalEdit>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AgendaEditSheet(index: index, proposal: current),
    );
    if (result != null && mounted) {
      setState(() => _edits[index] = result);
    }
  }

  Future<void> _undo(String agendaId) async {
    final undo = widget.onUndoAgenda;
    if (undo == null || _undoing.contains(agendaId)) return;
    setState(() => _undoing.add(agendaId));
    try {
      final ok = await undo(agendaId);
      if (mounted && ok) {
        setState(() => widget.group.undoneAgendaIds.add(agendaId));
      }
    } finally {
      if (mounted) setState(() => _undoing.remove(agendaId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    switch (group.stage) {
      case AiActionGroupStage.pending:
        final approval = group.approval;
        if (approval == null || !widget.active) return const SizedBox.shrink();
        return _buildPending(context, approval);
      case AiActionGroupStage.submitting:
        return _buildSubmitting(context, group.approval);
      case AiActionGroupStage.cancelled:
        return _buildCompactCancelled(context, group.approval);
      case AiActionGroupStage.settled:
        return _buildSettled(context, group);
    }
  }

  Widget _buildPending(BuildContext context, AiTaskApproval approval) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final items = approval.items;
    if (items.isEmpty) {
      return _inlineCard(
        context,
        Icons.fact_check_outlined,
        '请确认${approval.operation}',
        [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: .45),
              ),
            ),
            child: SelectionArea(
              child: Text(
                approval.target,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => widget.onDecide(
                  approval,
                  const AiApprovalDecision(approved: true),
                  const {},
                ),
                icon: const Icon(Icons.check_rounded, size: 18),
                label: Text(approval.accept),
              ),
              OutlinedButton(
                onPressed: () => widget.onDecide(
                  approval,
                  const AiApprovalDecision(approved: false),
                  const {},
                ),
                child: Text(approval.reject),
              ),
            ],
          ),
        ],
      );
    }

    final multi = items.length > 1;
    final singleEditable =
        items.length == 1 && items.single.agenda?.editable == true;
    final selectedList = _selected.toList()..sort();
    final primaryLabel = multi
        ? '${approval.accept}（${selectedList.length}）'
        : approval.accept;
    final isLocalAll = items.every((e) => e.isLocal);
    final headerIcon = isLocalAll
        ? (items.every((e) => e.agenda?.isTask == true)
              ? Icons.checklist_rounded
              : Icons.event_outlined)
        : Icons.fact_check_outlined;

    return _inlineCard(context, headerIcon, approval.operation, [
      for (final (index, item) in items.indexed) ...[
        if (index > 0)
          Divider(
            height: 16,
            thickness: .6,
            color: colors.outlineVariant.withValues(alpha: .55),
          ),
        _pendingItemRow(context, index, item, multi: multi),
      ],
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.icon(
            onPressed: multi && selectedList.isEmpty
                ? null
                : () => widget.onDecide(
                    approval,
                    AiApprovalDecision(
                      approved: true,
                      selectedIndices: multi ? selectedList : null,
                      edits: _edits.values.toList(growable: false),
                    ),
                    Map.of(_edits),
                  ),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: Text(primaryLabel),
          ),
          if (singleEditable)
            OutlinedButton.icon(
              onPressed: () => _editAgendaItem(0, items.single.agenda!),
              icon: const Icon(Icons.edit_outlined, size: 16),
              label: const Text('修改'),
            ),
          OutlinedButton(
            onPressed: () => widget.onDecide(
              approval,
              const AiApprovalDecision(approved: false),
              const {},
            ),
            child: Text(approval.reject),
          ),
        ],
      ),
    ]);
  }

  Widget _pendingItemRow(
    BuildContext context,
    int index,
    AiApprovalItem item, {
    required bool multi,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final agenda = item.agenda;
    final checked = _selected.contains(index);

    Widget body;
    if (agenda != null) {
      final view = _effectiveAgenda(index, agenda);
      final timeText = formatAgendaProposalTime(view);
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _pill(
                context,
                view.isTask ? '待办' : '日程',
                colors.primaryContainer,
                colors.onPrimaryContainer,
              ),
              if (view.courseName case final course? when course.isNotEmpty)
                _pill(
                  context,
                  course,
                  colors.secondaryContainer,
                  colors.onSecondaryContainer,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            view.title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
              decoration: multi && !checked ? TextDecoration.lineThrough : null,
            ),
          ),
          if (timeText.isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              timeText,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (view.note case final note? when note.trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              '备注：${note.trim()}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          for (final conflict in item.conflicts)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 15,
                    color: colors.error,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      '冲突：$conflict',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    } else {
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            item.target,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          if (item.consequence.trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              item.consequence,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          for (final conflict in item.conflicts)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '冲突：$conflict',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.error,
                ),
              ),
            ),
        ],
      );
    }

    if (!multi) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: body),
        if (agenda != null && agenda.editable)
          IconButton(
            tooltip: '修改',
            visualDensity: VisualDensity.compact,
            onPressed: () => _editAgendaItem(index, agenda),
            icon: const Icon(Icons.edit_outlined, size: 18),
          ),
        Checkbox(
          visualDensity: VisualDensity.compact,
          value: checked,
          onChanged: (value) => setState(() {
            if (value == true) {
              _selected.add(index);
            } else {
              _selected.remove(index);
            }
          }),
        ),
      ],
    );
  }

  Widget _buildSubmitting(BuildContext context, AiTaskApproval? approval) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: .5)),
      ),
      child: Row(
        children: [
          SizedBox.square(
            dimension: 15,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: colors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              approval == null ? '正在提交…' : '正在${approval.operation}…',
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactCancelled(
    BuildContext context,
    AiTaskApproval? approval,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(Icons.cancel_outlined, size: 16, color: colors.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              approval == null ? '已取消办理' : '已取消 · ${approval.operation}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettled(BuildContext context, AiActionGroup group) {
    final receipts = group.receipts.values.toList(growable: false);
    if (receipts.isEmpty) {
      return _buildCompactCancelled(context, group.approval);
    }
    // 任意项结果未知或失败或多项混合时，保持完整逐项回执确保安全可见
    final allSucceeded = receipts.every(
      (r) => r.state == AiLedgerState.succeeded,
    );
    if (allSucceeded && receipts.length == 1) {
      final item = receipts.single;
      return _buildCompactSuccess(context, group, item);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in receipts)
          if (item.state == AiLedgerState.succeeded &&
              item.agendaId != null &&
              widget.onUndoAgenda != null)
            _buildCompactSuccess(context, group, item)
          else
            LedgerCard(
              item,
              softened:
                  widget.softenFailed && item.state == AiLedgerState.failed,
              key: ValueKey(item.operation),
            ),
      ],
    );
  }

  Widget _buildCompactSuccess(
    BuildContext context,
    AiActionGroup group,
    AiLedgerReceipt item,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final agendaId = item.agendaId;
    final undone = agendaId != null && group.undoneAgendaIds.contains(agendaId);
    final openAgenda = item.tool == 'manage_agenda'
        ? widget.openOriginal('agenda')
        : null;
    final canUndo = !undone && agendaId != null && widget.onUndoAgenda != null;
    return Container(
      key: ValueKey(item.operation),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (undone ? colors.outlineVariant : colors.primary).withValues(
            alpha: .28,
          ),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            undone ? Icons.undo_rounded : Icons.check_circle_outline,
            size: 18,
            color: undone ? colors.onSurfaceVariant : colors.primary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  undone ? '已撤销' : _receiptHeader('已核实生效', item.actionLabel),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: undone ? colors.onSurfaceVariant : colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  item.target,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    decoration: undone ? TextDecoration.lineThrough : null,
                    color: undone ? colors.onSurfaceVariant : colors.onSurface,
                  ),
                ),
              ],
            ),
          ),
          if (openAgenda != null && !undone)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: openAgenda,
              child: const Text('查看'),
            ),
          if (canUndo)
            TextButton(
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: _undoing.contains(agendaId)
                  ? null
                  : () => _undo(agendaId),
              child: Text(_undoing.contains(agendaId) ? '撤销中…' : '撤销'),
            ),
        ],
      ),
    );
  }
}

Widget _pill(
  BuildContext context,
  String text,
  Color background,
  Color foreground,
) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
  decoration: BoxDecoration(
    color: background,
    borderRadius: BorderRadius.circular(10),
  ),
  child: Text(
    text,
    style: Theme.of(context).textTheme.labelSmall?.copyWith(
      color: foreground,
      fontWeight: FontWeight.w600,
    ),
  ),
);

class _AgendaEditSheet extends StatefulWidget {
  const _AgendaEditSheet({required this.index, required this.proposal});
  final int index;
  final AiAgendaProposal proposal;

  @override
  State<_AgendaEditSheet> createState() => _AgendaEditSheetState();
}

class _AgendaEditSheetState extends State<_AgendaEditSheet> {
  late final TextEditingController _title;
  late final TextEditingController _note;
  late DateTime _start;
  DateTime? _end;
  late bool _allDay;
  bool _clearCourse = false;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.proposal.title);
    _note = TextEditingController(text: widget.proposal.note ?? '');
    _start = _parseBeijingStamp(widget.proposal.start) ?? DateTime.now();
    _end = _parseBeijingStamp(widget.proposal.end);
    _allDay = widget.proposal.allDay;
  }

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDateTime({required bool isEnd}) async {
    final base = isEnd
        ? (_end ?? _start.add(const Duration(hours: 1)))
        : _start;
    final date = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
    if (date == null || !mounted) return;
    if (_allDay && !widget.proposal.isTask) {
      setState(() {
        final midnight = DateTime(date.year, date.month, date.day);
        if (isEnd) {
          _end = midnight.add(const Duration(days: 1));
        } else {
          _start = midnight;
          if (_end == null || !_end!.isAfter(_start)) {
            _end = _start.add(const Duration(days: 1));
          }
        }
      });
      return;
    }
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: base.hour, minute: base.minute),
    );
    if (time == null || !mounted) return;
    final picked = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    setState(() {
      if (isEnd) {
        _end = picked;
      } else {
        final delta = _end?.difference(_start);
        _start = picked;
        if (!widget.proposal.isTask && delta != null && delta > Duration.zero) {
          _end = picked.add(delta);
        }
      }
    });
  }

  void _save() {
    final title = _title.text.trim();
    if (title.isEmpty) return;
    final isTask = widget.proposal.isTask;
    if (!isTask && (_end == null || !_end!.isAfter(_start))) return;
    Navigator.pop(
      context,
      AiApprovalEdit(
        index: widget.index,
        title: title,
        start: formatBeijingStamp(_start),
        end: isTask ? null : formatBeijingStamp(_end!),
        allDay: isTask ? false : _allDay,
        clearCourse: _clearCourse,
        note: _note.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTask = widget.proposal.isTask;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final course = _clearCourse ? null : widget.proposal.courseName;
    final validRange = isTask || (_end != null && _end!.isAfter(_start));
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottom),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isTask ? '修改待办' : '修改日程',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _title,
                decoration: const InputDecoration(
                  labelText: '标题',
                  border: OutlineInputBorder(),
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              if (!isTask)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('全天'),
                  value: _allDay,
                  onChanged: (value) => setState(() {
                    _allDay = value;
                    if (value) {
                      _start = DateTime(_start.year, _start.month, _start.day);
                      _end = _start.add(const Duration(days: 1));
                    }
                  }),
                ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(isTask ? '截止时间' : '开始时间'),
                subtitle: Text(
                  '${_formatDateLabel(_start)} ${_allDay && !isTask ? '00:00' : _formatClock(_start)}',
                ),
                trailing: const Icon(Icons.schedule_outlined),
                onTap: () => _pickDateTime(isEnd: false),
              ),
              if (!isTask)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('结束时间'),
                  subtitle: Text(
                    _end == null
                        ? '未设置'
                        : '${_formatDateLabel(_end!)} ${_allDay ? '00:00' : _formatClock(_end!)}',
                  ),
                  trailing: const Icon(Icons.schedule_outlined),
                  onTap: () => _pickDateTime(isEnd: true),
                ),
              if (course != null && course.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      const Text('关联课程：'),
                      InputChip(
                        label: Text(course),
                        onDeleted: () => setState(() => _clearCourse = true),
                      ),
                    ],
                  ),
                ),
              TextField(
                controller: _note,
                decoration: const InputDecoration(
                  labelText: '备注（可选）',
                  border: OutlineInputBorder(),
                ),
                maxLines: 2,
              ),
              const SizedBox(height: 14),
              FilledButton(
                onPressed: _title.text.trim().isEmpty || !validRange
                    ? null
                    : _save,
                child: const Text('应用修改'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _inlineCard(
  BuildContext context,
  IconData icon,
  String title,
  List<Widget> children, {
  Widget? trailing,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  return Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: colors.primary.withValues(alpha: .24)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: colors.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ?trailing,
          ],
        ),
        const SizedBox(height: 10),
        ...children,
      ],
    ),
  );
}

class _QuestionCard extends StatefulWidget {
  const _QuestionCard({required this.step, required this.onChoice, super.key});
  final AiTaskQuestion step;
  final ValueChanged<String?> onChoice;
  @override
  State<_QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<_QuestionCard> {
  final _custom = TextEditingController();
  @override
  void dispose() {
    _custom.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _custom.text.trim();
    if (text.isNotEmpty) widget.onChoice(text);
  }

  @override
  Widget build(BuildContext context) {
    final step = widget.step;
    return _inlineCard(
      context,
      Icons.help_outline_rounded,
      step.question,
      [
        if (step.options.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final option in step.options)
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: () => widget.onChoice(option),
                  child: Text(option),
                ),
            ],
          ),
        if (step.allowCustom) ...[
          if (step.options.isNotEmpty) const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _custom,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    hintText: '其他（自定义输入）',
                    filled: true,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              ValueListenableBuilder(
                valueListenable: _custom,
                builder: (context, value, _) => IconButton.filled(
                  tooltip: '发送自填答案',
                  onPressed: value.text.trim().isEmpty ? null : _submit,
                  icon: const Icon(Icons.send_rounded, size: 18),
                ),
              ),
            ],
          ),
        ],
      ],
      trailing: TextButton(
        onPressed: () => widget.onChoice(null),
        child: const Text('跳过'),
      ),
    );
  }
}
