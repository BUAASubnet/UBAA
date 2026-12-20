import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

class ChatDisclosure extends StatefulWidget {
  const ChatDisclosure({
    required this.label,
    required this.leading,
    required this.content,
    super.key,
  });
  final String label;
  final Widget leading, content;
  @override
  State<ChatDisclosure> createState() => _ChatDisclosureState();
}

class _ChatDisclosureState extends State<ChatDisclosure> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    const duration = Duration(milliseconds: 180);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: DefaultTextStyle(
          style: theme.textTheme.bodySmall!.copyWith(color: muted),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                expanded: _open,
                button: true,
                child: InkWell(
                  onTap: () => setState(() => _open = !_open),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        IconTheme(
                          data: IconThemeData(size: 16, color: muted),
                          child: widget.leading,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        AnimatedRotation(
                          turns: _open ? 0.5 : 0,
                          duration: duration,
                          child: Icon(
                            Icons.keyboard_arrow_down,
                            size: 18,
                            color: muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: duration,
                alignment: Alignment.topCenter,
                child: _open
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                        child: widget.content,
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class ToolSteps extends StatelessWidget {
  const ToolSteps({required this.steps, required this.active, super.key});

  final Iterable<AiToolStep> steps;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final list = steps.toList(growable: false);
    final running = list.where((step) => step.state == AiToolStepState.running);
    final failed = list
        .where((step) => step.state == AiToolStepState.failed)
        .length;
    final busy = active && running.isNotEmpty;
    final label = busy
        ? '正在${running.first.title}…'
        : list.length == 1
        ? '${failed > 0 ? '未完成' : '已完成'}：${list.first.title}'
        : failed > 0
        ? '已调用 ${list.length} 个工具（$failed 项失败）'
        : '已调用 ${list.length} 个工具';
    return ChatDisclosure(
      label: label,
      leading: busy
          ? const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              failed > 0 ? Icons.error_outline : Icons.check_rounded,
              color: failed > 0 ? Theme.of(context).colorScheme.error : null,
            ),
      content: Column(children: [for (final step in list) _row(context, step)]),
    );
  }

  Widget _row(BuildContext context, AiToolStep step) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (icon, status, color) = switch (step.state) {
      AiToolStepState.running when active => (
        Icons.pending_outlined,
        '执行中',
        colors.primary,
      ),
      AiToolStepState.running => (
        Icons.stop_circle_outlined,
        '已中断',
        colors.onSurfaceVariant,
      ),
      AiToolStepState.done => (
        Icons.check_circle_outline,
        '已完成',
        colors.primary,
      ),
      AiToolStepState.failed => (Icons.error_outline, '失败', colors.error),
    };
    final details = [
      step.summary,
      step.detail,
    ].nonNulls.where((text) => text.isNotEmpty).join(' · ');
    return Padding(
      key: ValueKey(step.stepId),
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, color: color, size: 16, semanticLabel: status),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  step.title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurface,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    details,
                    style: theme.textTheme.labelSmall?.copyWith(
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
}
