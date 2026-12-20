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
    final running = steps.where(
      (step) => step.state == AiToolStepState.running,
    );
    final busy = active && running.isNotEmpty;
    return ChatDisclosure(
      key: ValueKey(busy),
      label: busy ? '正在${running.first.title}…' : '已调用 ${steps.length} 个工具',
      leading: busy
          ? const SizedBox.square(
              dimension: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.check_rounded),
      content: Column(
        children: [for (final step in steps) _row(context, step)],
      ),
    );
  }

  Widget _row(BuildContext context, AiToolStep step) {
    final colors = Theme.of(context).colorScheme;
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
    ].nonNulls.where((text) => text.isNotEmpty).join('\n');
    return ListTile(
      key: ValueKey(step.stepId),
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: color, size: 18, semanticLabel: status),
      title: Text(step.title),
      subtitle: details.isEmpty ? null : Text(details),
    );
  }
}
