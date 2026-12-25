import 'package:flutter/material.dart';
import 'package:ubaa_app/src/ui/theme.dart';

/// 课表周次与成绩学期共用的 12px 圆角描边周期切换器。
class UiPeriodSwitcher extends StatelessWidget {
  const UiPeriodSwitcher({
    super.key,
    required this.prevTooltip,
    required this.nextTooltip,
    required this.onPrev,
    required this.onNext,
    required this.centerChild,
  });

  final String prevTooltip;
  final String nextTooltip;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final Widget centerChild;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.65),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: [
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: prevTooltip,
              icon: const Icon(Icons.chevron_left),
              onPressed: onPrev,
            ),
            Expanded(child: Center(child: centerChild)),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: nextTooltip,
              icon: const Icon(Icons.chevron_right),
              onPressed: onNext,
            ),
          ],
        ),
      ),
    );
  }
}
