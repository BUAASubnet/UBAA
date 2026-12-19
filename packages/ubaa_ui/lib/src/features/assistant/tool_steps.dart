import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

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
    final colors = Theme.of(context).colorScheme;
    final label = busy
        ? '正在${running.first.title}${running.length > 1 ? '等 ${running.length} 项' : ''}…'
        : '已调用 ${steps.length} 个工具';
    return ExpansionTile(
      key: ValueKey(busy),
      tilePadding: EdgeInsets.zero,
      shape: const Border(),
      dense: true,
      leading: Icon(
        Icons.account_tree_outlined,
        size: 20,
        color: colors.primary,
      ),
      title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      children: [for (final step in steps) _row(context, step)],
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
      contentPadding: const EdgeInsetsDirectional.only(start: 12),
      leading: Icon(icon, color: color, size: 18, semanticLabel: status),
      title: Text(step.title),
      subtitle: details.isEmpty ? null : Text(details),
    );
  }
}
