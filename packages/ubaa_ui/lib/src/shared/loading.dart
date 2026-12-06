import 'package:flutter/material.dart';
import 'package:ubaa_ui/src/theme.dart';

/// 小型读取指示器；默认居中并保持在常规字号缩放范围内，避免在紧凑区域内撑破布局。
class LoadingGlyph extends StatelessWidget {
  const LoadingGlyph({super.key, this.dimension = 18, this.color});
  final double dimension;
  final Color? color;
  @override
  Widget build(BuildContext context) => Center(
    widthFactor: 1,
    heightFactor: 1,
    child: SizedBox.square(
      dimension: dimension,
      child: CircularProgressIndicator(strokeWidth: 2, color: color),
    ),
  );
}

/// 静态低对比骨架条块：不使用无限循环动画，避免测试中 pumpAndSettle 超时。
class UiSkeletonBox extends StatelessWidget {
  const UiSkeletonBox({
    this.width,
    required this.height,
    this.radius = 8,
    super.key,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(radius),
      ),
    ),
  );
}

/// 页面与首页分区的静态骨架占位卡片。
class UiSkeleton extends StatelessWidget {
  const UiSkeleton({this.compact = false, super.key});

  final bool compact;

  Widget _card(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        border: Border.all(
          color: colors.outlineVariant.withValues(alpha: 0.65),
        ),
      ),
      child: const Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FractionallySizedBox(
              widthFactor: 0.52,
              child: UiSkeletonBox(height: 16),
            ),
            SizedBox(height: 10),
            FractionallySizedBox(
              widthFactor: 0.84,
              child: UiSkeletonBox(height: 12),
            ),
            SizedBox(height: 8),
            FractionallySizedBox(
              widthFactor: 0.38,
              child: UiSkeletonBox(height: 12),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (compact) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: _card(context),
      );
    }
    return Padding(
      padding: UbaaTheme.pageInsets(context, top: 8, bottom: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _card(context),
          const SizedBox(height: 12),
          _card(context),
          const SizedBox(height: 12),
          _card(context),
        ],
      ),
    );
  }
}

/// 首次读取的内容占位，直接展示静态低对比骨架屏。
class LoadingPlaceholder extends StatelessWidget {
  const LoadingPlaceholder({this.compact = false, super.key});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final Widget content = Semantics(
      label: '正在加载',
      excludeSemantics: true,
      child: UiSkeleton(compact: compact),
    );
    return compact ? SizedBox(height: 120, child: content) : content;
  }
}

/// 刷新期间保留按钮位置并禁止重复触发，不改变内容布局。
class RefreshActionButton extends StatefulWidget {
  const RefreshActionButton({
    required this.onRefresh,
    required this.tooltip,
    super.key,
  });
  final Future<void> Function() onRefresh;
  final String tooltip;
  @override
  State<RefreshActionButton> createState() => _RefreshActionButtonState();
}

class _RefreshActionButtonState extends State<RefreshActionButton> {
  bool _busy = false;
  Future<void> _refresh() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRefresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: widget.tooltip,
    onPressed: _busy ? null : _refresh,
    icon: _busy ? const LoadingGlyph() : const Icon(Icons.refresh),
  );
}
