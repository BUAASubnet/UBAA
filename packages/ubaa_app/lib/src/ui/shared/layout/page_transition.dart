import 'package:flutter/material.dart';

/// 页面与分页内容切换的轻量过渡，以及左缘侧滑返回。
///
/// 内容由状态切换而不是路由，子树始终是同一个；[pageKey] 变化时整体淡入并横向
/// 滑入一小段。方向由 [order] 决定：变大（进入下一级、翻到后一周）从右侧，变小
/// （返回、翻到前一周）从左侧；[order] 不变或 [lane] 变化时只淡入。[onBack]
/// 不为空时，从左缘向右拖动内容跟手移动，超过三分之一宽度或快速甩动即返回。
class UiPageTransition extends StatefulWidget {
  const UiPageTransition({
    super.key,
    required this.pageKey,
    required this.order,
    required this.child,
    this.lane,
    this.onBack,
    this.active = true,
  });

  /// 当前页面的标识；同级切换（底栏分类）传相同的值，不播放过渡。
  final Object? pageKey;

  /// 当前页面在前后顺序中的位置：页面层级的深度，或周次、日期的序号。
  final int order;

  /// [order] 所属的序列（如视图类型、学期）；换了序列的两个位置不比较前后。
  final Object? lane;
  final VoidCallback? onBack;

  /// 离屏保活页面重新激活时置为 true，避免跨失活期重设深度后播放反向过渡。
  final bool active;
  final Widget child;

  @override
  State<UiPageTransition> createState() => _UiPageTransitionState();
}

class _UiPageTransitionState extends State<UiPageTransition>
    with TickerProviderStateMixin {
  static const _edge = 24.0;
  static const _shift = 28.0;

  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
    value: 1,
  );
  late final CurvedAnimation _fadeCurve = CurvedAnimation(
    parent: _enter,
    curve: Curves.easeOutCubic,
  );
  late final AnimationController _settle = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  int _from = 1;
  final _drag = ValueNotifier<double>(0);
  double _settleFrom = 0;
  late final Listenable _translateListenable = Listenable.merge([
    _enter,
    _drag,
  ]);

  @override
  void initState() {
    super.initState();
    _settle.addListener(_syncSettle);
  }

  void _syncSettle() {
    _drag.value = _settleFrom * (1 - _settle.value);
  }

  @override
  void didUpdateWidget(covariant UiPageTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pageKey != widget.pageKey) {
      _settle.stop();
      _drag.value = 0;
      if (!oldWidget.active ||
          !widget.active ||
          MediaQuery.disableAnimationsOf(context)) {
        _enter.value = 1;
        return;
      }
      _from = oldWidget.lane != widget.lane
          ? 0
          : widget.order.compareTo(oldWidget.order).sign;
      _enter.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _settle.removeListener(_syncSettle);
    _fadeCurve.dispose();
    _enter.dispose();
    _settle.dispose();
    _drag.dispose();
    super.dispose();
  }

  void _end(DragEndDetails details, double width) {
    final back = widget.onBack;
    if (back != null &&
        (_drag.value > width / 3 || (details.primaryVelocity ?? 0) > 600)) {
      back();
      // 页面标识没有变化（如页面内部自行返回上一步）时回到原位。
      if (mounted && _drag.value != 0) _release();
      return;
    }
    _release();
  }

  void _release() {
    _settleFrom = _drag.value;
    _settle.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final content = FadeTransition(
      opacity: _fadeCurve,
      child: AnimatedBuilder(
        animation: _translateListenable,
        builder: (context, child) {
          final t = _fadeCurve.value;
          return Transform.translate(
            offset: Offset(_from * _shift * (1 - t) + _drag.value, 0),
            child: child,
          );
        },
        // 过渡只改变位置和透明度，正文的绘制结果可以跨动画帧复用。
        child: RepaintBoundary(child: widget.child),
      ),
    );
    // 内容始终处在同一层级：侧滑区域的有无不能让页面子树重建而丢失状态。
    final swipe = widget.onBack != null && !rtl;
    return LayoutBuilder(
      builder: (context, constraints) => Stack(
        children: [
          Positioned.fill(child: content),
          if (swipe)
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: _edge,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                excludeFromSemantics: true,
                onHorizontalDragStart: (_) => _settle.stop(),
                onHorizontalDragUpdate: (details) {
                  _drag.value = (_drag.value + details.delta.dx).clamp(
                    0.0,
                    constraints.maxWidth,
                  );
                },
                onHorizontalDragEnd: (details) =>
                    _end(details, constraints.maxWidth),
                onHorizontalDragCancel: _release,
              ),
            ),
        ],
      ),
    );
  }
}

final _routeEnteringWatchers = Expando<Set<Animation<double>>>();

/// 二级路由推入动画进行中返回 true，供重型列表避开转场首帧后再完成构建。
///
/// 通过监听 [ModalRoute.animation] 状态变化触发单次重建，离开 forward 状态后立即移除监听。
bool uiIsRouteEnteringOf(BuildContext context) {
  final animation = ModalRoute.of(context)?.animation;
  if (animation == null) return false;
  final entering =
      animation.status == AnimationStatus.forward && animation.value < 1.0;
  if (entering && context is Element) {
    final watched = _routeEnteringWatchers[context] ??= {};
    if (watched.add(animation)) {
      void onStatus(AnimationStatus status) {
        if (status == AnimationStatus.forward) return;
        animation.removeStatusListener(onStatus);
        watched.remove(animation);
        if (context.mounted) context.markNeedsBuild();
      }

      animation.addStatusListener(onStatus);
    }
  }
  return entering;
}
