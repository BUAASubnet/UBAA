import 'package:flutter/material.dart';

import '../../shared/tab_navigation.dart' show CompactNavigationBar;
import '../../shared/feature_catalog.dart' show UiDestination;

double _navBarHeight(BuildContext context) =>
    56 + (MediaQuery.textScalerOf(context).scale(12) - 12) * 3;

double uiShellBottomBarHeight(BuildContext context) =>
    CompactNavigationBar.topGap +
    _navBarHeight(context) +
    CompactNavigationBar.effectiveBottomInset(context);

/// 窄屏底部导航：放四个分类和“我的”；设置、关于与退出收在“我的”页。
Widget uiShellBottomBar(
  BuildContext context, {
  required int selectedIndex,
  required ValueChanged<int> onSelectTab,
  bool hasUpdateBadge = false,
}) => CompactNavigationBar(
  child: NavigationBar(
    height: _navBarHeight(context),
    selectedIndex: selectedIndex < UiDestination.settings.index
        ? selectedIndex
        : UiDestination.me.index,
    onDestinationSelected: onSelectTab,
    destinations: UiDestination.values.take(UiDestination.settings.index).map((
      tab,
    ) {
      final showBadge = hasUpdateBadge && tab == UiDestination.me;
      return NavigationDestination(
        key: ValueKey<String>('tab-${tab.label}'),
        icon: Badge(isLabelVisible: showBadge, child: Icon(tab.icon)),
        selectedIcon: Badge(
          isLabelVisible: showBadge,
          child: Icon(tab.selectedIcon),
        ),
        label: tab.label,
      );
    }).toList(),
  ),
);
