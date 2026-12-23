import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

class AiModelTag extends StatelessWidget {
  const AiModelTag(this.label, {this.icon, this.color, super.key});
  final String label;
  final IconData? icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tint = color ?? theme.colorScheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tint.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: tint),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(color: tint),
            ),
          ),
        ],
      ),
    );
  }
}

class AiCapabilityTags extends StatelessWidget {
  const AiCapabilityTags(this.record, {this.compact = false, super.key});
  final AiProbeRecord record;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget tag(String title, AiSupport support) {
      final (icon, color, status) = switch (support) {
        AiSupport.supported => (
          Icons.check_circle_outline,
          colors.primary,
          '支持',
        ),
        AiSupport.unsupported => (Icons.cancel_outlined, colors.error, '不支持'),
        AiSupport.unknown => (
          Icons.help_outline_rounded,
          colors.onSurfaceVariant,
          '未确认',
        ),
      };
      if (compact) {
        return Semantics(
          label: '$title $status',
          excludeSemantics: true,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 3),
              Text(
                title,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        );
      }
      return AiModelTag('$title $status', icon: icon, color: color);
    }

    return Wrap(
      spacing: compact ? 12 : 6,
      runSpacing: compact ? 4 : 8,
      children: [
        tag(compact ? '流式' : '流式输出', record.streaming),
        tag(compact ? '工具' : '工具调用', record.tools),
        tag(compact ? '图片' : '图片识别', record.vision),
        tag(compact ? '推理' : '思考推理', record.reasoning),
        if (compact && record.nonStreaming)
          Text(
            '普通模式',
            style: theme.textTheme.labelSmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

class AiProbeDetails extends StatelessWidget {
  const AiProbeDetails({
    required this.record,
    this.report,
    this.saveBeforeTest = false,
    super.key,
  });
  final AiProbeRecord record;
  final AiCapabilities? report;
  final bool saveBeforeTest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      liveRegion: true,
      child: Card.outlined(
        margin: const EdgeInsets.only(bottom: 12),
        color: colors.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    report == null ? '上次测试' : '连接测试通过',
                    style: theme.textTheme.titleSmall,
                  ),
                  if (report case final r?) ...[
                    const SizedBox(width: 8),
                    AiModelTag(r.protocol.label),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              AiCapabilityTags(record),
              for (final detail in [
                if (record.nonStreaming) '已切换为普通模式，回答会一次显示。',
                ?report?.streamIssue,
                ?report?.toolIssue,
                if (saveBeforeTest) '连接已修改。请保存后重新测试，以便记住本次连接的能力。',
              ])
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    detail,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
