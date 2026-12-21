import 'package:flutter/material.dart';

/// 窄屏分页只启用当前页的动画，已访问页面保留状态。
/// 点击底栏切换分组时播放轻量的跨标签淡入，横滑切页则保持跟手滑动。
class TabPager extends StatefulWidget {
  const TabPager({
    super.key,
    required this.controller,
    required this.selectedIndex,
    required this.enabled,
    required this.itemCount,
    required this.onSelected,
    required this.itemBuilder,
  });
  final PageController controller;
  final int selectedIndex, itemCount;
  final bool enabled;
  final ValueChanged<int> onSelected;
  final IndexedWidgetBuilder itemBuilder;

  @override
  State<TabPager> createState() => _TabPagerState();
}

class _TabPagerState extends State<TabPager>
    with SingleTickerProviderStateMixin {
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
    value: 1,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _fade,
    curve: Curves.easeOutCubic,
  );
  late final Animation<double> _opacity = Tween<double>(
    begin: 0.88,
    end: 1.0,
  ).animate(_curve);

  @override
  void didUpdateWidget(covariant TabPager oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedIndex != widget.selectedIndex &&
        !MediaQuery.disableAnimationsOf(context)) {
      final page = widget.controller.hasClients
          ? widget.controller.page?.round()
          : null;
      if (page != null && page != widget.selectedIndex) {
        _fade.forward(from: 0);
      }
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _opacity,
    child: PageView.builder(
      controller: widget.controller,
      physics: widget.enabled ? null : const NeverScrollableScrollPhysics(),
      itemCount: widget.itemCount,
      onPageChanged: (index) {
        if (index != widget.selectedIndex) widget.onSelected(index);
      },
      itemBuilder: (context, index) => _KeepAlivePage(
        key: ValueKey(index),
        child: TickerMode(
          enabled: index == widget.selectedIndex,
          child: widget.itemBuilder(context, index),
        ),
      ),
    ),
  );
}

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

/// 滑出屏幕的分页保留状态，避免首页与“我的”每次滑回都重建。
class _KeepAlivePage extends StatefulWidget {
  const _KeepAlivePage({super.key, required this.child});
  final Widget child;

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// 设置页及宽屏卸载分页后，以当前选中项重建分页控制器。
PageController currentTabPager(PageController current, int index) {
  if (current.hasClients || current.initialPage == index) return current;
  current.dispose();
  return PageController(initialPage: index, keepPage: false);
}
