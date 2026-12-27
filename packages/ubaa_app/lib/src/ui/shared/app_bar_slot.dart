import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart' show FeatureId;

/// 页面放到顶栏右上角的低频控件（例如校区切换）。
/// 按功能分别登记，外壳只显示当前打开功能的控件。
class UiAppBarSlot extends InheritedWidget {
  const UiAppBarSlot({required this.slot, this.isAlive, required super.child});
  final ValueNotifier<Map<FeatureId, Widget>> slot;
  final bool Function()? isAlive;

  /// 在帧结束后登记或清除；[action] 为 null 时只清除本功能的控件。
  static void publish(BuildContext context, FeatureId feature, Widget? action) {
    final scope = context.getInheritedWidgetOfExactType<UiAppBarSlot>();
    if (scope == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scope.isAlive != null && !scope.isAlive!()) return;
      final next = {...scope.slot.value};
      if (action != null) {
        next[feature] = action;
      } else if (next.remove(feature) == null) {
        return;
      }
      scope.slot.value = next;
    });
  }

  @override
  bool updateShouldNotify(UiAppBarSlot oldWidget) =>
      slot != oldWidget.slot || isAlive != oldWidget.isAlive;
}

/// 校园服务二级页向主壳顶栏上报的同步状态。
@immutable
class UiUtilitySyncState {
  const UiUtilitySyncState({
    this.onRefresh,
    this.busy = false,
    this.updatedAt,
    this.notice,
    this.onShowDetails,
    this.refreshTooltip = '刷新',
  });

  final Future<void> Function()? onRefresh;
  final bool busy;
  final DateTime? updatedAt;
  final String? notice;
  final VoidCallback? onShowDetails;
  final String refreshTooltip;

  @override
  bool operator ==(Object other) =>
      other is UiUtilitySyncState &&
      onRefresh == other.onRefresh &&
      busy == other.busy &&
      updatedAt == other.updatedAt &&
      notice == other.notice &&
      onShowDetails == other.onShowDetails &&
      refreshTooltip == other.refreshTooltip;

  @override
  int get hashCode => Object.hash(
    onRefresh,
    busy,
    updatedAt,
    notice,
    onShowDetails,
    refreshTooltip,
  );
}

/// 校园服务二级页向主壳顶栏同步状态的共享作用域。
/// 按 [scopeKey] 分别登记，主壳顶栏与刷新快捷键只消费当前激活服务页的状态。
class UiUtilitySyncScope extends InheritedWidget {
  const UiUtilitySyncScope({
    super.key,
    required this.slot,
    this.isAlive,
    this.scopeKey,
    required super.child,
  });

  final ValueNotifier<Map<Object, UiUtilitySyncState>> slot;
  final bool Function()? isAlive;

  /// 当前路由实例绑定的局部同步槽键；非空时优先于调用方传入的共享 key，
  /// 避免跨标签同时打开同一校园服务页时互相覆盖或误注销。
  final Object? scopeKey;

  static bool hasScope(BuildContext context) =>
      context.getInheritedWidgetOfExactType<UiUtilitySyncScope>() != null;

  static UiUtilitySyncScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<UiUtilitySyncScope>();

  /// 在帧结束后登记或清除指定 [scopeKey] 的同步状态；[state] 为 null 时清除。
  static void publish(
    BuildContext context,
    Object scopeKey,
    UiUtilitySyncState? state,
  ) {
    final scope = maybeOf(context);
    if (scope == null) return;
    scope.publishState(scopeKey, state);
  }

  /// 直接向作用域登记或清除，适用于 `dispose()` 等无法再查 ancestor 的生命周期。
  void publishState(Object scopeKey, UiUtilitySyncState? state) {
    final effectiveKey = this.scopeKey ?? scopeKey;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isAlive != null && !isAlive!()) return;
      final existing = slot.value[effectiveKey];
      if (state == null ? existing == null : existing == state) return;
      final next = {...slot.value};
      if (state != null) {
        next[effectiveKey] = state;
      } else {
        next.remove(effectiveKey);
      }
      slot.value = next;
    });
  }

  @override
  bool updateShouldNotify(UiUtilitySyncScope oldWidget) =>
      slot != oldWidget.slot ||
      isAlive != oldWidget.isAlive ||
      scopeKey != oldWidget.scopeKey;
}

/// 顶栏里的紧凑选择：显示当前项，点开列出全部选项。
class UiAppBarPicker<T> extends StatelessWidget {
  const UiAppBarPicker({
    super.key,
    required this.tooltip,
    required this.value,
    required this.options,
    this.onSelected,
  });
  final String tooltip;
  final T? value;
  final List<(T, String)> options;
  final ValueChanged<T>? onSelected;

  @override
  Widget build(BuildContext context) {
    final current = options.where((o) => o.$1 == value).firstOrNull;
    return PopupMenuButton<T>(
      tooltip: tooltip,
      enabled: onSelected != null && options.isNotEmpty,
      initialValue: value,
      onSelected: (v) {
        if (v != value) onSelected?.call(v);
      },
      itemBuilder: (_) => [
        for (final option in options)
          CheckedPopupMenuItem<T>(
            value: option.$1,
            checked: option.$1 == value,
            child: Text(option.$2),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.place_outlined, size: 18),
            const SizedBox(width: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: Text(
                current?.$2 ?? tooltip,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            const Icon(Icons.arrow_drop_down, size: 20),
          ],
        ),
      ),
    );
  }
}
