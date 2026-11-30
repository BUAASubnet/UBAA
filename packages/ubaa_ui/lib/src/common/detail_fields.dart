import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../shared/text.dart' show uiHiddenAcademicField;

/// 详情里的“字段名 · 值”一行：字段名固定宽度、次要色，值可换行，多行之间左缘对齐。
class DetailField extends StatelessWidget {
  const DetailField({
    required this.label,
    required this.value,
    this.valueStyle,
  });

  final String label;
  final String value;

  /// 需要强调时（如临近截止）覆盖值的样式。
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(value, style: valueStyle ?? theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

/// 用于没有专用展示模型的条目，保留通用字段和该条目的操作。
class FeatureDetailCard extends StatelessWidget {
  const FeatureDetailCard({required this.detail, required this.actions});

  final FeatureDetail detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(detail.title, style: theme.textTheme.titleMedium),
            if (detail.subtitle case final subtitle?
                when subtitle.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(subtitle, style: theme.textTheme.bodySmall),
            ],
            for (final field in detail.fields.where(
              (field) => !uiHiddenAcademicField(field.label),
            )) ...[
              const SizedBox(height: 8),
              DetailField(label: field.label, value: field.value),
            ],
            ...actions,
          ],
        ),
      ),
    );
  }
}
