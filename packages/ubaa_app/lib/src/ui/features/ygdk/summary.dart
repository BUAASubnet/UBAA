import 'package:flutter/material.dart';
import '../../theme.dart' show UbaaTheme;
import 'package:ubaa_app/domain.dart';

class YgdkSummary extends StatelessWidget {
  const YgdkSummary(this.overview, {this.statisticsKnown = true});
  final bool statisticsKnown;
  final YgdkOverview overview;
  @override
  Widget build(BuildContext context) {
    final summary = overview.summary;
    final termCount = statisticsKnown ? summary.observedTermCount : null;
    final termTarget = summary.termTarget;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          termCount == null
              ? '本学期认定次数 --'
              : (termTarget ?? 0) > 0
              ? '本学期认定次数 $termCount / $termTarget'
              : '本学期认定次数 $termCount 次',
          style: theme.textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        // 有学期目标时用进度条直观显示完成度，达标后改用成功色。
        if (termCount != null && (termTarget ?? 0) > 0) ...[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: (termCount / termTarget!).clamp(0, 1).toDouble(),
            minHeight: 6,
            borderRadius: BorderRadius.circular(4),
            color: termCount >= termTarget
                ? UbaaTheme.success(theme.colorScheme)
                : null,
          ),
        ],
        if (statisticsKnown && summary.weekCount != null) ...[
          const SizedBox(height: 8),
          Text(
            summary.weekTarget == null
                ? '本周打卡 ${summary.weekCount} 次'
                : '本周打卡 ${summary.weekCount} / ${summary.weekTarget}',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
