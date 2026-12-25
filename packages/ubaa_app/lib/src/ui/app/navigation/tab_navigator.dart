import 'package:flutter/cupertino.dart' show CupertinoPageRoute;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../features/course_hub/navigation.dart' show CourseHubPage;
import '../../shared/feature_catalog.dart' show UiDestination;
import 'shell_utility.dart';

/// 按平台选择原生转场路由：iOS/macOS 使用侧滑返回，其余平台使用 Material 路由。
PageRoute<T> shellRoute<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  required RouteSettings settings,
}) {
  final platform = Theme.of(context).platform;
  if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
    return CupertinoPageRoute<T>(settings: settings, builder: builder);
  }
  return MaterialPageRoute<T>(settings: settings, builder: builder);
}

/// 每个标签页嵌套导航栈中的路由元数据，作为主壳可见性与业务副作用的唯一事实来源。
sealed class TabRouteInfo {
  const TabRouteInfo();
}

final class TabRootRouteInfo extends TabRouteInfo {
  const TabRootRouteInfo(this.tab);
  final UiDestination tab;
}

final class FeatureRouteInfo extends TabRouteInfo {
  const FeatureRouteInfo(this.feature, {this.fromHome = false});
  final FeatureId feature;
  final bool fromHome;
}

final class UtilityRouteInfo extends TabRouteInfo {
  const UtilityRouteInfo(this.utility);
  final ShellUtility utility;
}

final class CourseHubRouteInfo extends TabRouteInfo {
  const CourseHubRouteInfo(this.page, this.courseKey);
  final CourseHubPage page;
  final String? courseKey;
}

/// 跟踪单个标签页嵌套 [Navigator] 的栈深与栈顶路由。
class TabRouteObserver extends NavigatorObserver {
  TabRouteObserver({required this.onChanged});

  final VoidCallback onChanged;
  final List<Route<dynamic>> _stack = [];
  final Set<Route<dynamic>> _popups = {};
  final ValueNotifier<int> depth = ValueNotifier<int>(1);
  final ValueNotifier<Route<dynamic>?> topRoute =
      ValueNotifier<Route<dynamic>?>(null);

  Route<dynamic>? get currentRoute => _stack.isEmpty ? null : _stack.last;

  /// 返回栈顶或其最近的带标签路由元数据，避免未携带元数据的子页或弹窗丢失归属页面。
  TabRouteInfo? get topInfo {
    for (var i = _stack.length - 1; i >= 0; i--) {
      if (_stack[i].settings.arguments case final TabRouteInfo info) {
        return info;
      }
    }
    return null;
  }

  bool get hasPopup => _popups.isNotEmpty;

  bool get canPop => _stack.length > 1 || _popups.isNotEmpty;

  void _sync() {
    final nextDepth = _stack.isEmpty ? 1 : _stack.length;
    final nextTop = _stack.isEmpty ? null : _stack.last;
    if (depth.value != nextDepth) depth.value = nextDepth;
    if (!identical(topRoute.value, nextTop)) topRoute.value = nextTop;
    onChanged();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PageRoute) {
      _stack.add(route);
      _sync();
    } else if (route is PopupRoute) {
      if (_popups.add(route)) _sync();
    }
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_stack.remove(route) || _popups.remove(route)) _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_stack.remove(route) || _popups.remove(route)) _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _stack.indexOf(oldRoute);
    if (index >= 0) {
      if (newRoute is PageRoute) {
        _stack[index] = newRoute;
      } else {
        _stack.removeAt(index);
        if (newRoute is PopupRoute) _popups.add(newRoute);
      }
      _sync();
      return;
    }
    final removedPopup = oldRoute != null && _popups.remove(oldRoute);
    if (newRoute is PageRoute) {
      _stack.add(newRoute);
      _sync();
    } else if (newRoute is PopupRoute) {
      final addedPopup = _popups.add(newRoute);
      if (removedPopup || addedPopup) _sync();
    } else if (removedPopup) {
      _sync();
    }
  }

  void dispose() {
    depth.dispose();
    topRoute.dispose();
  }
}

/// 单个标签页的懒挂载嵌套导航器槽位，离屏时关闭 Ticker 并冻结无谓重建。
class TabNavigatorSlot extends StatefulWidget {
  const TabNavigatorSlot({
    super.key,
    required this.tab,
    required this.active,
    required this.visited,
    required this.navigatorKey,
    required this.observer,
    required this.rootBuilder,
  });

  final UiDestination tab;
  final bool active;
  final bool visited;
  final GlobalKey<NavigatorState> navigatorKey;
  final TabRouteObserver observer;
  final WidgetBuilder rootBuilder;

  @override
  State<TabNavigatorSlot> createState() => _TabNavigatorSlotState();
}

class _TabNavigatorSlotState extends State<TabNavigatorSlot> {
  late final ValueNotifier<bool> _active = ValueNotifier<bool>(widget.active);

  @override
  void didUpdateWidget(covariant TabNavigatorSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active.value != widget.active) {
      _active.value = widget.active;
    }
  }

  @override
  void dispose() {
    _active.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visited) return const SizedBox.shrink();
    return TickerMode(
      enabled: widget.active,
      child: Navigator(
        key: widget.navigatorKey,
        observers: [widget.observer],
        onGenerateInitialRoutes: (navigator, _) => [
          shellRoute<void>(
            context: navigator.context,
            settings: RouteSettings(
              name: 'tab:${widget.tab.name}',
              arguments: TabRootRouteInfo(widget.tab),
            ),
            builder: (_) => ValueListenableBuilder<bool>(
              valueListenable: _active,
              builder: (_, isTabActive, _) => ValueListenableBuilder<int>(
                valueListenable: widget.observer.depth,
                builder: (_, depth, _) => UiRetainedOffscreenSlot(
                  active: isTabActive && depth <= 1,
                  builder: widget.rootBuilder,
                ),
              ),
            ),
          ),
        ],
        onGenerateRoute: (_) => null,
      ),
    );
  }
}

/// 每个功能页的轻量本地记忆，替代常驻离屏子树保存搜索词、筛选条件与滚动位置。
final class FeatureViewState {
  String searchText = '';
  FeatureQuery? activeQuery;
  Object? lastCacheEpoch;
  final PageStorageBucket storage = PageStorageBucket();
}

final class FeatureViewMemory {
  final Map<FeatureId, FeatureViewState> _states = {};

  FeatureViewState of(FeatureId feature) =>
      _states.putIfAbsent(feature, FeatureViewState.new);

  void clear() => _states.clear();

  void clearQueries() {
    for (final state in _states.values) {
      state.activeQuery = null;
    }
  }
}

/// 离屏保活槽位：失活边界构建一次以同步 visible=false 等状态，随后冻结重建，
/// 重新激活时再用最新数据重建。
class UiRetainedOffscreenSlot extends StatefulWidget {
  const UiRetainedOffscreenSlot({
    super.key,
    required this.active,
    required this.builder,
  });

  final bool active;
  final WidgetBuilder builder;

  @override
  State<UiRetainedOffscreenSlot> createState() =>
      _UiRetainedOffscreenSlotState();
}

class _UiRetainedOffscreenSlotState extends State<UiRetainedOffscreenSlot> {
  Widget? _cached;
  bool _wasActive = false;

  @override
  void didUpdateWidget(covariant UiRetainedOffscreenSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) {
      _wasActive = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.active || _cached == null || _wasActive) {
      _wasActive = false;
      _cached = widget.builder(context);
    }
    return _cached!;
  }
}
