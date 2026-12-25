import 'package:flutter/gestures.dart'
    show
        GestureVelocityTrackerBuilder,
        MultitouchDragStrategy,
        PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;

/// 接收最外层纵向滚动；横向表格和内嵌列表不触发整页刷新。
class PullToRefresh extends StatelessWidget {
  const PullToRefresh({
    required this.onRefresh,
    required this.child,
    this.enabled = true,
    super.key,
  });
  final Future<void> Function() onRefresh;
  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return RefreshIndicator(
      onRefresh: onRefresh,
      notificationPredicate: (notification) {
        if (!enabled || notification.metrics.axis != Axis.vertical)
          return false;
        var vertical = 0;
        var insideEditable = false;
        notification.context?.visitAncestorElements((element) {
          if (identical(element, context)) return false;
          final ancestor = element.widget;
          if (ancestor is EditableText) {
            insideEditable = true;
            return false;
          }
          if (ancestor is Scrollable &&
              axisDirectionToAxis(ancestor.axisDirection) == Axis.vertical) {
            vertical++;
          }
          return vertical < 2;
        });
        return !insideEditable && vertical <= 1;
      },
      child: ScrollConfiguration(
        behavior: _PullToRefreshScrollBehavior(
          delegate: behavior,
          scope: context,
        ),
        child: child,
      ),
    );
  }
}

/// 仅对最外层纵向滚动容器叠加 AlwaysScrollableScrollPhysics，避免内嵌横向滚动或
/// SelectableText/EditableText 内部 Scrollable 继承该物理特性后拦截整页上下滑动。
class _PullToRefreshScrollBehavior extends ScrollBehavior {
  const _PullToRefreshScrollBehavior({
    required this.delegate,
    required this.scope,
  });

  final ScrollBehavior delegate;
  final BuildContext scope;

  @override
  TargetPlatform getPlatform(BuildContext context) =>
      delegate.getPlatform(context);

  @override
  Set<PointerDeviceKind> get dragDevices => delegate.dragDevices;

  @override
  MultitouchDragStrategy getMultitouchDragStrategy(BuildContext context) =>
      delegate.getMultitouchDragStrategy(context);

  @override
  Set<LogicalKeyboardKey> get pointerAxisModifiers =>
      delegate.pointerAxisModifiers;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => delegate.buildScrollbar(context, child, details);

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) => delegate.buildOverscrollIndicator(context, child, details);

  @override
  GestureVelocityTrackerBuilder velocityTrackerBuilder(BuildContext context) =>
      delegate.velocityTrackerBuilder(context);

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => delegate.getKeyboardDismissBehavior(context);

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    final base = delegate.getScrollPhysics(context);
    if (!_isOuterVerticalScrollable(context, scope)) return base;
    return AlwaysScrollableScrollPhysics(parent: base);
  }

  @override
  bool shouldNotify(covariant _PullToRefreshScrollBehavior oldDelegate) =>
      !identical(oldDelegate.scope, scope) ||
      oldDelegate.delegate.runtimeType != delegate.runtimeType ||
      (oldDelegate.delegate != delegate &&
          delegate.shouldNotify(oldDelegate.delegate));
}

bool _isOuterVerticalScrollable(
  BuildContext scrollContext,
  BuildContext scope,
) {
  if (!scrollContext.mounted) return false;
  final widget = scrollContext.widget;
  if (widget is! Scrollable ||
      axisDirectionToAxis(widget.axisDirection) != Axis.vertical) {
    return false;
  }
  var outer = true;
  var reachedScope = false;
  scrollContext.visitAncestorElements((element) {
    if (identical(element, scope)) {
      reachedScope = true;
      return false;
    }
    final ancestor = element.widget;
    if (ancestor is EditableText ||
        (ancestor is Scrollable &&
            axisDirectionToAxis(ancestor.axisDirection) == Axis.vertical)) {
      outer = false;
      return false;
    }
    return true;
  });
  return reachedScope && outer;
}

/// 空内容和错误仍占满正文，并提供可下拉的纵向滚动区域。
class RefreshViewport extends StatelessWidget {
  const RefreshViewport({required this.child, super.key});
  final Widget child;
  @override
  Widget build(BuildContext context) => CustomScrollView(
    physics: const AlwaysScrollableScrollPhysics(),
    slivers: [SliverFillRemaining(hasScrollBody: false, child: child)],
  );
}
