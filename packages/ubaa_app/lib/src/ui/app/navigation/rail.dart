import 'package:flutter/material.dart';

import '../../features/home/shell_helpers.dart' show homeRailButtonStyle;
import '../../shared/feature_catalog.dart' show UiDestination;

/// 宽屏侧边导航：窄于 1000 时为图标栏，更宽时为带文字的抽屉式列表。
Widget uiShellRail(
  BuildContext context, {
  required int selectedIndex,
  required Widget Function(bool extended) leading,
  Widget? Function(bool extended)? assistant,
  required ValueChanged<int> onSelectTab,
  bool hasUpdateBadge = false,
}) {
  final extended = MediaQuery.sizeOf(context).width >= 1000;
  final colors = Theme.of(context).colorScheme;
  final assistantWidget = assistant?.call(extended);
  if (!extended) {
    final railButtonStyle = homeRailButtonStyle(colors);
    // 矮窗口收紧间距、设置与关于紧跟分组（侧栏自身可滚动），不再遮住分组且保留更新入口。
    return LayoutBuilder(
      builder: (context, constraints) {
        final short = constraints.maxHeight < 560;
        return NavigationRail(
          scrollable: true,
          minWidth: 88,
          selectedIndex: selectedIndex < 4 ? selectedIndex : null,
          onDestinationSelected: onSelectTab,
          labelType: short
              ? NavigationRailLabelType.none
              : NavigationRailLabelType.all,
          leading: assistantWidget == null
              ? leading(false)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    leading(false),
                    SizedBox(height: short ? 6 : 12),
                    assistantWidget,
                    SizedBox(height: short ? 4 : 8),
                  ],
                ),
          trailingAtBottom: !short,
          trailing: Padding(
            padding: EdgeInsets.only(bottom: short ? 8 : 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: UiDestination.settings.label,
                  isSelected: selectedIndex == UiDestination.settings.index,
                  style: railButtonStyle,
                  onPressed: () => onSelectTab(UiDestination.settings.index),
                  icon: Icon(UiDestination.settings.icon),
                  selectedIcon: Icon(UiDestination.settings.selectedIcon),
                ),
                SizedBox(height: short ? 4 : 8),
                IconButton(
                  tooltip: UiDestination.about.label,
                  isSelected: selectedIndex == UiDestination.about.index,
                  style: railButtonStyle,
                  onPressed: () => onSelectTab(UiDestination.about.index),
                  icon: Badge(
                    isLabelVisible: hasUpdateBadge,
                    child: Icon(UiDestination.about.icon),
                  ),
                  selectedIcon: Badge(
                    isLabelVisible: hasUpdateBadge,
                    child: Icon(UiDestination.about.selectedIcon),
                  ),
                ),
              ],
            ),
          ),
          destinations: UiDestination.values
              .take(4)
              .map(
                (tab) => NavigationRailDestination(
                  padding: EdgeInsets.symmetric(vertical: short ? 0 : 4),
                  icon: Tooltip(
                    message: tab.label,
                    excludeFromSemantics: true,
                    child: Icon(tab.icon),
                  ),
                  selectedIcon: Tooltip(
                    message: tab.label,
                    excludeFromSemantics: true,
                    child: Icon(tab.selectedIcon),
                  ),
                  label: Text(
                    tab.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              )
              .toList(),
        );
      },
    );
  }
  Widget entry(
    UiDestination tab, {
    bool? badge,
    EdgeInsetsGeometry padding = const EdgeInsets.symmetric(
      horizontal: 12,
      vertical: 3,
    ),
  }) {
    final selected = selectedIndex == tab.index;
    final icon = Icon(selected ? tab.selectedIcon : tab.icon);
    return Padding(
      padding: padding,
      child: ListTile(
        selected: selected,
        selectedTileColor: colors.secondaryContainer,
        selectedColor: colors.onSecondaryContainer,
        leading: badge == null
            ? icon
            : Badge(isLabelVisible: badge, child: icon),
        title: Text(tab.label),
        onTap: () => onSelectTab(tab.index),
      ),
    );
  }

  return Material(
    color: colors.surfaceContainer,
    child: SizedBox(
      width: 248,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                12,
                16,
                12,
                assistantWidget == null ? 16 : 8,
              ),
              child: leading(true),
            ),
            if (assistantWidget != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: assistantWidget,
              ),
            Expanded(
              child: ListView(
                primary: false,
                children: [
                  for (final tab in UiDestination.values.take(4)) entry(tab),
                ],
              ),
            ),
            entry(UiDestination.settings),
            entry(
              UiDestination.about,
              badge: hasUpdateBadge,
              padding: const EdgeInsets.fromLTRB(12, 3, 12, 16),
            ),
          ],
        ),
      ),
    ),
  );
}
