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
  });

  /// 当前页面的标识；同级切换（底栏分类）传相同的值，不播放过渡。
  final Object? pageKey;

  /// 当前页面在前后顺序中的位置：页面层级的深度，或周次、日期的序号。
  final int order;

  /// [order] 所属的序列（如视图类型、学期）；换了序列的两个位置不比较前后。
  final Object? lane;
  final VoidCallback? onBack;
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
      if (MediaQuery.disableAnimationsOf(context)) {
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

/// 顶层分页与全屏二级页之间的双向协同转场。
///
/// 临时二级页（工具页、课程中心等）在退场动画完成后彻底销毁；
/// 持久二级槽位（已访问功能浏览器的保活栈）退场后仅转为 Offstage 并停用动画，
/// 以便从功能列表退出再重入时保留本地搜索、筛选与滚动位置。
class UiSecondaryRouteLayer extends StatefulWidget {
  const UiSecondaryRouteLayer({
    super.key,
    required this.root,
    required this.secondary,
    required this.secondaryKey,
    this.persistentSecondary,
    this.persistentActive = false,
    this.resetEpoch = 0,
    this.onBack,
  });

  final Widget root;
  final Widget? secondary;
  final Object? secondaryKey;
  final Widget? persistentSecondary;
  final bool persistentActive;
  final int resetEpoch;
  final VoidCallback? onBack;

  /// 二级页推入动画进行中返回 true，供重型列表避开转场首帧后再完成构建。
  static bool isRouteEnteringOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_UiRouteTransitionScope>()
          ?.entering ??
      false;

  @override
  State<UiSecondaryRouteLayer> createState() => _UiSecondaryRouteLayerState();
}

class _UiRouteTransitionScope extends InheritedWidget {
  const _UiRouteTransitionScope({required this.entering, required super.child});
  final bool entering;

  @override
  bool updateShouldNotify(_UiRouteTransitionScope oldWidget) =>
      oldWidget.entering != entering;
}

class _UiSecondaryRouteLayerState extends State<UiSecondaryRouteLayer>
    with SingleTickerProviderStateMixin {
  static const _edge = 24.0;
  static const _parallax = 24.0;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    reverseDuration: const Duration(milliseconds: 200),
    value: _hasTarget(widget) ? 1 : 0,
  );
  late final CurvedAnimation _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  Widget? _shownSecondary;
  Object? _shownKey;
  bool _showingPersistent = false;
  bool _dragging = false;

  static bool _hasTarget(UiSecondaryRouteLayer w) =>
      w.persistentActive || w.secondary != null;

  @override
  void initState() {
    super.initState();
    _showingPersistent = widget.persistentActive;
    _shownSecondary = widget.persistentActive ? null : widget.secondary;
    _shownKey = widget.persistentActive ? null : widget.secondaryKey;
    _controller.addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !_hasTarget(widget) &&
        (_shownSecondary != null || _showingPersistent) &&
        mounted) {
      setState(() {
        _shownSecondary = null;
        _shownKey = null;
        _showingPersistent = false;
      });
    }
  }

  @override
  void didUpdateWidget(covariant UiSecondaryRouteLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetEpoch != widget.resetEpoch) {
      _dragging = false;
      _showingPersistent = widget.persistentActive;
      _shownSecondary = widget.persistentActive ? null : widget.secondary;
      _shownKey = widget.persistentActive ? null : widget.secondaryKey;
      _controller.value = _hasTarget(widget) ? 1 : 0;
      return;
    }
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    if (widget.persistentActive) {
      final wasActive = oldWidget.persistentActive;
      _showingPersistent = true;
      _shownSecondary = null;
      _shownKey = null;
      if (!wasActive) {
        if (disableAnim) {
          _controller.value = 1;
        } else {
          _controller.forward(from: 0);
        }
      } else if (!_dragging && _controller.value < 1) {
        _controller.forward();
      }
      return;
    }
    if (widget.secondary != null) {
      final keyChanged =
          _showingPersistent ||
          _shownSecondary == null ||
          widget.secondaryKey != _shownKey;
      _showingPersistent = false;
      _shownSecondary = widget.secondary;
      _shownKey = widget.secondaryKey;
      if (keyChanged) {
        if (disableAnim) {
          _controller.value = 1;
        } else {
          _controller.forward(from: 0);
        }
      } else if (!_dragging && _controller.value < 1) {
        _controller.forward();
      }
      return;
    }
    if (_hasTarget(oldWidget)) {
      if (disableAnim) {
        _controller.value = 0;
        _shownSecondary = null;
        _shownKey = null;
        _showingPersistent = false;
      } else if (_controller.status != AnimationStatus.reverse) {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _endDrag(DragEndDetails details, double width) {
    _dragging = false;
    final back = widget.onBack;
    if (back != null &&
        (_controller.value < 0.67 || (details.primaryVelocity ?? 0) > 600)) {
      back();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _hasTarget(widget) &&
            _controller.value < 1 &&
            !_controller.isAnimating) {
          _controller.forward();
        }
      });
      return;
    }
    _controller.forward();
  }

  Widget _wrapSlide(
    Widget child,
    double width,
    double t,
    Color outline,
    Color surface,
  ) => Transform.translate(
    offset: Offset(width * (1 - t), 0),
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: t < 1
            ? Border(left: BorderSide(color: outline, width: 0.5))
            : null,
      ),
      child: RepaintBoundary(
        child: Material(color: surface, child: child),
      ),
    ),
  );

  Widget _buildEdgeDetector(double maxWidth) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    excludeFromSemantics: true,
    onHorizontalDragStart: (_) {
      _dragging = true;
      _controller.stop();
    },
    onHorizontalDragUpdate: (details) {
      final width = maxWidth <= 0 ? 1.0 : maxWidth;
      _controller.value = (_controller.value - details.delta.dx / width).clamp(
        0.0,
        1.0,
      );
    },
    onHorizontalDragEnd: (details) => _endDrag(details, maxWidth),
    onHorizontalDragCancel: () {
      _dragging = false;
      _controller.forward();
    },
  );

  Widget _buildStack(
    double maxWidth,
    bool swipe,
    Color outline,
    Color surface,
  ) {
    final t = _curve.value;
    final showEphemeral = !_showingPersistent && _shownSecondary != null;
    final showPersistent =
        _showingPersistent && widget.persistentSecondary != null;
    final hasOverlay = showEphemeral || showPersistent;
    final fullyCovered =
        hasOverlay &&
        t == 1.0 &&
        _controller.status != AnimationStatus.reverse &&
        !_dragging;
    return Stack(
      children: [
        Positioned.fill(
          key: const ValueKey<String>('root-layer'),
          child: Offstage(
            offstage: fullyCovered,
            child: ExcludeFocus(
              excluding: hasOverlay,
              child: TickerMode(
                enabled: !fullyCovered,
                child: IgnorePointer(
                  ignoring: hasOverlay,
                  child: Transform.translate(
                    offset: Offset(-_parallax * t, 0),
                    child: RepaintBoundary(child: widget.root),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          key: const ValueKey<String>('scrim-layer'),
          child: hasOverlay && t > 0 && !fullyCovered
              ? IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.14 * t),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (widget.persistentSecondary case final persistent?)
          Positioned.fill(
            key: const ValueKey<String>('persistent-secondary-layer'),
            child: _UiRouteTransitionScope(
              entering:
                  showPersistent &&
                  _controller.status == AnimationStatus.forward &&
                  !_dragging,
              child: Offstage(
                offstage: !showPersistent,
                child: ExcludeFocus(
                  excluding: !widget.persistentActive,
                  child: TickerMode(
                    enabled: showPersistent,
                    child: _wrapSlide(
                      persistent,
                      maxWidth,
                      showPersistent ? t : 1,
                      outline,
                      surface,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (showEphemeral)
          Positioned.fill(
            key: ValueKey<Object>(('ephemeral', _shownKey)),
            child: _UiRouteTransitionScope(
              entering:
                  _controller.status == AnimationStatus.forward && !_dragging,
              child: _wrapSlide(
                _shownSecondary!,
                maxWidth,
                t,
                outline,
                surface,
              ),
            ),
          ),
        if (swipe)
          Positioned(
            key: const ValueKey<String>('edge-back-layer'),
            left: 0,
            top: 0,
            bottom: 0,
            width: _edge,
            child: _buildEdgeDetector(maxWidth),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final swipe = widget.onBack != null && _hasTarget(widget) && !rtl;
    final theme = Theme.of(context);
    final outline = theme.colorScheme.outlineVariant;
    final surface = theme.scaffoldBackgroundColor;
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: _controller,
        builder: (context, _) =>
            _buildStack(constraints.maxWidth, swipe, outline, surface),
      ),
    );
  }
}
