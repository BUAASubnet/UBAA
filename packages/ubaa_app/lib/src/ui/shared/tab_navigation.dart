import 'package:flutter/material.dart';

/// 底栏顶部留白 8pt，底部由 NavigationBar 保留系统安全区。
///
/// Android 的导航按钮占满安全区，必须完整避让；iOS 的 Home 指示条只占底部一小条，
/// 安全区最多保留 20pt，底栏与系统标签栏差不多高。
class CompactNavigationBar extends StatelessWidget {
  const CompactNavigationBar({super.key, required this.child});

  static const double topGap = 8;
  static const double _maxIosBottomInset = 20;

  static double effectiveBottomInset(BuildContext context) {
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    return theme.platform == TargetPlatform.iOS &&
            padding.bottom > _maxIosBottomInset
        ? _maxIosBottomInset
        : padding.bottom;
  }

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    final trimTop = padding.top > 0;
    final trimBottom =
        theme.platform == TargetPlatform.iOS &&
        padding.bottom > _maxIosBottomInset;
    return DecoratedBox(
      decoration: BoxDecoration(
        color:
            theme.navigationBarTheme.backgroundColor ??
            theme.colorScheme.surfaceContainer,
        border: Border(
          top: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.65),
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.only(top: topGap),
        child: trimTop || trimBottom
            ? MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding: padding.copyWith(
                    top: trimTop ? 0 : padding.top,
                    bottom: trimBottom ? _maxIosBottomInset : padding.bottom,
                  ),
                ),
                child: child,
              )
            : child,
      ),
    );
  }
}
