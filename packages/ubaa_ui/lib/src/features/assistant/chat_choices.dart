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
      case AiTaskApproval():
        final theme = Theme.of(context);
        final colors = theme.colorScheme;
        return _inlineCard(
          context,
          Icons.fact_check_outlined,
          '请确认${step.operation}',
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
                  step.target,
                  style: theme.textTheme.bodyMedium?.copyWith(height: 1.45),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => answer(() => step.respond(true)),
                  icon: const Icon(Icons.check_rounded, size: 18),
                  label: Text(step.accept),
                ),
                OutlinedButton(
                  onPressed: () => answer(() => step.respond(false)),
                  child: Text(step.reject),
                ),
              ],
            ),
          ],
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
