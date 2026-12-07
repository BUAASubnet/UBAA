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

/// 首次读取的线性进度条占位。
class LoadingPlaceholder extends StatelessWidget {
  const LoadingPlaceholder({this.compact = false, super.key});
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bar = LinearProgressIndicator(
      minHeight: 4,
      borderRadius: BorderRadius.circular(999),
      backgroundColor: colors.surfaceContainerHighest,
    );
    final content = Semantics(
      label: '正在加载',
      excludeSemantics: true,
      child: compact
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: bar,
            )
          : Padding(
              padding: UbaaTheme.pageInsets(context, top: 8, bottom: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [bar],
              ),
            ),
    );
    return content;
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
