import 'package:flutter/material.dart';
import '../../theme.dart' show UbaaTheme;
import '../feedback.dart' show UbaaTopFeedbackHost;
import '../loading.dart' show UiBodyLoadingScope, UiBodyLoadingTracker;
import '../scroll_gutters.dart' show ScrollGutters;

/// 独立推入页的统一轻量页壳：提供加载进度协调、顶部 3px 同步条、滚动 1px 分割线、
/// 响应式宽度约束与底部安全区处理。
class UiSubPageScaffold extends StatefulWidget {
  const UiSubPageScaffold({
    super.key,
    required this.appBar,
    required this.body,
    this.maxWidth = UbaaTheme.pageMaxWidth,
    this.bottomNavigationBar,
    this.safeBottom = true,
    this.topFeedbackHost = false,
  });

  final PreferredSizeWidget appBar;
  final Widget body;
  final double maxWidth;
  final Widget? bottomNavigationBar;
  final bool safeBottom;
  final bool topFeedbackHost;

  @override
  State<UiSubPageScaffold> createState() => _UiSubPageScaffoldState();
}

class _UiSubPageScaffoldState extends State<UiSubPageScaffold> {
  final _bodyLoading = UiBodyLoadingTracker();
  bool _scrolled = false;

  @override
  void dispose() {
    _bodyLoading.dispose();
    super.dispose();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical || notification.depth != 0) {
      return false;
    }
    final next = notification.metrics.pixels > 0.5;
    if (next != _scrolled) setState(() => _scrolled = next);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    Widget body = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ScrollGutters(
            maxWidth: widget.maxWidth,
            child: SafeArea(
              top: false,
              bottom: widget.safeBottom,
              child: widget.body,
            ),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: ListenableBuilder(
              listenable: _bodyLoading,
              builder: (context, _) {
                if (_bodyLoading.showTopProgressBar) {
                  return Semantics(
                    label: '正在更新',
                    liveRegion: true,
                    excludeSemantics: true,
                    child: const LinearProgressIndicator(
                      key: ValueKey<String>('subpage-sync-progress'),
                      minHeight: 3,
                      backgroundColor: Colors.transparent,
                    ),
                  );
                }
                if (_scrolled) {
                  return SizedBox(
                    height: 1,
                    child: ColoredBox(
                      key: const ValueKey<String>(
                        'subpage-header-scrolled-divider',
                      ),
                      color: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: 0.65),
                    ),
                  );
                }
                return const SizedBox.shrink();
              },
            ),
          ),
        ],
      ),
    );
    if (widget.topFeedbackHost) body = UbaaTopFeedbackHost(child: body);
    final theme = Theme.of(context);
    final appBarBg =
        (widget.appBar is AppBar
            ? (widget.appBar as AppBar).backgroundColor
            : null) ??
        theme.appBarTheme.backgroundColor ??
        theme.colorScheme.surface;
    return UiBodyLoadingScope(
      tracker: _bodyLoading,
      child: Scaffold(
        appBar: PreferredSize(
          preferredSize: widget.appBar.preferredSize,
          child: Material(
            color: appBarBg,
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxWidth),
                child: widget.appBar,
              ),
            ),
          ),
        ),
        body: body,
        bottomNavigationBar: widget.bottomNavigationBar,
      ),
    );
  }
}
