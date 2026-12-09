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
    this.canBackListenable,
    this.canBack,
  });

  final Widget root;
  final Widget? secondary;
  final Object? secondaryKey;
  final Widget? persistentSecondary;
  final bool persistentActive;
  final int resetEpoch;
  final VoidCallback? onBack;
  final Listenable? canBackListenable;
  final bool Function()? canBack;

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
    with TickerProviderStateMixin {
  static const _edge = 24.0;
  static const _parallax = 24.0;

  late final AnimationController _ephemeralController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    reverseDuration: const Duration(milliseconds: 200),
    value: widget.secondary != null ? 1 : 0,
  );
  late final CurvedAnimation _ephemeralCurve = CurvedAnimation(
    parent: _ephemeralController,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final AnimationController _persistentController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    reverseDuration: const Duration(milliseconds: 200),
    value: widget.persistentActive ? 1 : 0,
  );
  late final CurvedAnimation _persistentCurve = CurvedAnimation(
    parent: _persistentController,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Listenable _mergedAnimation = Listenable.merge([
    _ephemeralController,
    _persistentController,
  ]);

  Widget? _shownSecondary;
  Object? _shownKey;
  bool _showingPersistent = false;
  bool _dragging = false;
  AnimationController? _draggingController;

  static bool _hasTarget(UiSecondaryRouteLayer w) =>
      w.persistentActive || w.secondary != null;

  @override
  void initState() {
    super.initState();
    _showingPersistent = widget.persistentActive;
    _shownSecondary = widget.secondary;
    _shownKey = widget.secondary == null ? null : widget.secondaryKey;
    _ephemeralController.addStatusListener(_handleEphemeralStatus);
    _persistentController.addStatusListener(_handlePersistentStatus);
  }

  void _handleEphemeralStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        widget.secondary == null &&
        _shownSecondary != null &&
        mounted) {
      setState(() {
        _shownSecondary = null;
        _shownKey = null;
      });
    }
  }

  void _handlePersistentStatus(AnimationStatus status) {
    if (status == AnimationStatus.dismissed &&
        !widget.persistentActive &&
        _showingPersistent &&
        mounted) {
      setState(() => _showingPersistent = false);
    }
  }

  void _resetLayerState() {
    _dragging = false;
    _draggingController = null;
    _showingPersistent = widget.persistentActive;
    _shownSecondary = widget.secondary;
    _shownKey = widget.secondary == null ? null : widget.secondaryKey;
    _ephemeralController.value = widget.secondary != null ? 1 : 0;
    _persistentController.value = widget.persistentActive ? 1 : 0;
  }

  void _updatePersistentActive(
    UiSecondaryRouteLayer oldWidget,
    bool disableAnim,
  ) {
    if (widget.secondary != null) {
      _shownSecondary = widget.secondary;
      _shownKey = widget.secondaryKey;
      _ephemeralController.value = 1;
    } else {
      _shownSecondary = null;
      _shownKey = null;
      _ephemeralController.value = 0;
    }
    _showingPersistent = true;
    if (!oldWidget.persistentActive) {
      if (disableAnim) {
        _persistentController.value = 1;
      } else {
        _persistentController.forward(from: 0);
      }
    } else if (!_dragging && _persistentController.value < 1) {
      _persistentController.forward();
    }
  }

  void _updateEphemeralActive(
    UiSecondaryRouteLayer oldWidget,
    bool disableAnim,
  ) {
    final sameEphemeral =
        _shownSecondary != null && widget.secondaryKey == _shownKey;
    if (sameEphemeral) {
      _shownSecondary = widget.secondary;
      if (!_dragging && _ephemeralController.value < 1) {
        _ephemeralController.forward();
      }
      if (oldWidget.persistentActive || _showingPersistent) {
        if (disableAnim) {
          _persistentController.value = 0;
          _showingPersistent = false;
        } else if (_persistentController.status != AnimationStatus.reverse) {
          _persistentController.reverse();
        }
      }
      return;
    }
    _persistentController.value = 0;
    _showingPersistent = false;
    _shownSecondary = widget.secondary;
    _shownKey = widget.secondaryKey;
    if (disableAnim) {
      _ephemeralController.value = 1;
    } else {
      _ephemeralController.forward(from: 0);
    }
  }

  void _updateAllInactive(UiSecondaryRouteLayer oldWidget, bool disableAnim) {
    if (oldWidget.persistentActive) {
      if (_shownSecondary != null) {
        _shownSecondary = null;
        _shownKey = null;
        _ephemeralController.value = 0;
      }
      if (disableAnim) {
        _persistentController.value = 0;
        _showingPersistent = false;
      } else if (_persistentController.status != AnimationStatus.reverse) {
        _persistentController.reverse();
      }
      return;
    }
    if (oldWidget.secondary != null || _shownSecondary != null) {
      if (disableAnim) {
        _ephemeralController.value = 0;
        _shownSecondary = null;
        _shownKey = null;
        _persistentController.value = 0;
        _showingPersistent = false;
      } else {
        if (_showingPersistent) {
          _persistentController.value = 0;
          _showingPersistent = false;
        }
        if (_ephemeralController.status != AnimationStatus.reverse) {
          _ephemeralController.reverse();
        }
      }
    }
  }

  @override
  void didUpdateWidget(covariant UiSecondaryRouteLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetEpoch != widget.resetEpoch) {
      _resetLayerState();
      return;
    }
    final disableAnim = MediaQuery.disableAnimationsOf(context);
    if (widget.persistentActive) {
      _updatePersistentActive(oldWidget, disableAnim);
    } else if (widget.secondary != null) {
      _updateEphemeralActive(oldWidget, disableAnim);
    } else {
      _updateAllInactive(oldWidget, disableAnim);
    }
  }

  @override
  void dispose() {
    _ephemeralController.removeStatusListener(_handleEphemeralStatus);
    _persistentController.removeStatusListener(_handlePersistentStatus);
    _ephemeralCurve.dispose();
    _persistentCurve.dispose();
    _ephemeralController.dispose();
    _persistentController.dispose();
    super.dispose();
  }

  AnimationController? get _topController {
    if (widget.persistentActive) return _persistentController;
    if (widget.secondary != null) return _ephemeralController;
    return null;
  }

  void _endDrag(DragEndDetails details) {
    final controller = _draggingController ?? _topController;
    _dragging = false;
    _draggingController = null;
    if (controller == null) return;
    final back = widget.onBack;
    if (back != null &&
        (controller.value < 0.67 || (details.primaryVelocity ?? 0) > 600)) {
      final wasPersistent = identical(controller, _persistentController);
      back();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final stillActive = wasPersistent
            ? widget.persistentActive
            : widget.secondary != null && !widget.persistentActive;
        if (mounted &&
            stillActive &&
            controller.value < 1 &&
            !controller.isAnimating) {
          controller.forward();
        }
      });
      return;
    }
    controller.forward();
  }

  Widget _wrapSlide(
    Widget child,
    double width,
    double t,
    Color outline,
    Color surface, {
    double parallaxOffset = 0,
  }) => Transform.translate(
    offset: Offset(width * (1 - t) + parallaxOffset, 0),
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
    key: const ValueKey<String>('edge-back-layer'),
    behavior: HitTestBehavior.translucent,
    excludeFromSemantics: true,
    onHorizontalDragStart: (_) {
      final controller = _topController;
      if (controller == null) return;
      _dragging = true;
      _draggingController = controller;
      controller.stop();
    },
    onHorizontalDragUpdate: (details) {
      final controller = _draggingController;
      if (controller == null) return;
      final width = maxWidth <= 0 ? 1.0 : maxWidth;
      controller.value = (controller.value - details.delta.dx / width).clamp(
        0.0,
        1.0,
      );
    },
    onHorizontalDragEnd: _endDrag,
    onHorizontalDragCancel: () {
      final controller = _draggingController;
      _dragging = false;
      _draggingController = null;
      controller?.forward();
    },
  );

  Widget _buildEdgeBackLayer(double maxWidth) {
    final listenable = widget.canBackListenable;
    if (listenable == null) {
      return (widget.canBack?.call() ?? true)
          ? _buildEdgeDetector(maxWidth)
          : const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) => (widget.canBack?.call() ?? true)
          ? _buildEdgeDetector(maxWidth)
          : const SizedBox.shrink(),
    );
  }

  Widget _buildEphemeralLayer(
    double maxWidth,
    Color outline,
    Color surface,
    bool showPersistent,
    bool l1FullyCovered,
  ) {
    final t1 = _ephemeralCurve.value;
    final t2 = _persistentCurve.value;
    return Positioned.fill(
      key: ValueKey<Object>(('ephemeral', _shownKey)),
      child: Offstage(
        offstage: l1FullyCovered,
        child: ExcludeFocus(
          excluding: showPersistent,
          child: TickerMode(
            enabled: !l1FullyCovered,
            child: IgnorePointer(
              ignoring: showPersistent,
              child: _UiRouteTransitionScope(
                entering:
                    _ephemeralController.status == AnimationStatus.forward &&
                    !_dragging &&
                    !showPersistent,
                child: _wrapSlide(
                  _shownSecondary!,
                  maxWidth,
                  t1,
                  outline,
                  surface,
                  parallaxOffset: showPersistent ? -_parallax * t2 : 0,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPersistentLayer(
    Widget persistent,
    double maxWidth,
    Color outline,
    Color surface,
    bool showPersistent,
  ) {
    final t2 = _persistentCurve.value;
    return Positioned.fill(
      key: const ValueKey<String>('persistent-secondary-layer'),
      child: _UiRouteTransitionScope(
        entering:
            showPersistent &&
            _persistentController.status == AnimationStatus.forward &&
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
                showPersistent ? t2 : 1,
                outline,
                surface,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStack(
    double maxWidth,
    bool swipe,
    Color outline,
    Color surface,
  ) {
    final t1 = _ephemeralCurve.value;
    final t2 = _persistentCurve.value;
    final showEphemeral = _shownSecondary != null;
    final showPersistent =
        _showingPersistent && widget.persistentSecondary != null;
    final rootHasOverlay = showEphemeral || showPersistent;
    final rootOverlayT = showEphemeral ? t1 : (showPersistent ? t2 : 0.0);
    final draggingEphemeral =
        _dragging && identical(_draggingController, _ephemeralController);
    final draggingPersistent =
        _dragging && identical(_draggingController, _persistentController);
    final rootFullyCovered = showEphemeral
        ? t1 == 1.0 &&
              _ephemeralController.status != AnimationStatus.reverse &&
              !draggingEphemeral
        : showPersistent &&
              t2 == 1.0 &&
              _persistentController.status != AnimationStatus.reverse &&
              !draggingPersistent;
    final l1HasOverlay = showEphemeral && showPersistent;
    final l1FullyCovered =
        l1HasOverlay &&
        t2 == 1.0 &&
        _persistentController.status != AnimationStatus.reverse &&
        !draggingPersistent;
    return Stack(
      children: [
        Positioned.fill(
          key: const ValueKey<String>('root-layer'),
          child: Offstage(
            offstage: rootFullyCovered,
            child: ExcludeFocus(
              excluding: rootHasOverlay,
              child: TickerMode(
                enabled: !rootFullyCovered,
                child: IgnorePointer(
                  ignoring: rootHasOverlay,
                  child: Transform.translate(
                    offset: Offset(-_parallax * rootOverlayT, 0),
                    child: RepaintBoundary(child: widget.root),
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned.fill(
          key: const ValueKey<String>('scrim-layer'),
          child: rootHasOverlay && rootOverlayT > 0 && !rootFullyCovered
              ? IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.14 * rootOverlayT),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (showEphemeral)
          _buildEphemeralLayer(
            maxWidth,
            outline,
            surface,
            showPersistent,
            l1FullyCovered,
          ),
        Positioned.fill(
          key: const ValueKey<String>('secondary-scrim-layer'),
          child: l1HasOverlay && t2 > 0 && !l1FullyCovered
              ? IgnorePointer(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.14 * t2),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (widget.persistentSecondary case final persistent?)
          _buildPersistentLayer(
            persistent,
            maxWidth,
            outline,
            surface,
            showPersistent,
          ),
        if (swipe)
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: _edge,
            child: _buildEdgeBackLayer(maxWidth),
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
        animation: _mergedAnimation,
        builder: (context, _) =>
            _buildStack(constraints.maxWidth, swipe, outline, surface),
      ),
    );
  }
}
