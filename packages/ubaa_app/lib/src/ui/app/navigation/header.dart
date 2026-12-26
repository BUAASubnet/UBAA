import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../shared/feature_catalog.dart' show uiFeatureRegistration;
import '../../shared/layout/connection_status.dart';
import '../../theme.dart';

class UiShellHeaderSpec {
  const UiShellHeaderSpec({
    required this.visiblePage,
    required this.slots,
    required this.goBack,
    required this.selectTerm,
    required this.connectionStatus,
    required this.onReconnect,
    required this.onCompleteLogin,
    required this.syncStatusBuilder,
    required this.touchRefresh,
  });

  final ValueListenable<(FeatureSnapshot, String)?> visiblePage;
  final ValueListenable<Map<FeatureId, Widget>> slots;
  final VoidCallback goBack;
  final VoidCallback selectTerm;
  final String? connectionStatus;
  final VoidCallback? onReconnect;
  final ValueChanged<BuildContext>? onCompleteLogin;
  final Widget Function(FeatureId? feature, Future<void> Function()? refresh)
  syncStatusBuilder;
  final bool touchRefresh;

  AppBar build(
    BuildContext context, {
    required bool wide,
    required bool atRoot,
    required FeatureId? feature,
    required String rootTitle,
    required Future<void> Function()? refreshAction,
    Widget? trailingAction,
    String? titleOverride,
    bool backTooltip = true,
  }) => uiShellHeader(
    context,
    spec: this,
    wide: wide,
    atRoot: atRoot,
    feature: feature,
    rootTitle: rootTitle,
    syncStatus: syncStatusBuilder(feature, touchRefresh ? null : refreshAction),
    trailingAction: trailingAction,
    titleOverride: titleOverride,
    backTooltip: backTooltip,
  );
}

AppBar uiShellHeader(
  BuildContext context, {
  required UiShellHeaderSpec spec,
  required bool wide,
  required bool atRoot,
  required FeatureId? feature,
  required String rootTitle,
  required Widget syncStatus,
  Widget? trailingAction,
  String? titleOverride,
  bool backTooltip = true,
}) {
  final visiblePage = spec.visiblePage;
  final slots = spec.slots;
  final goBack = spec.goBack;
  final selectTerm = spec.selectTerm;
  final connectionStatus = spec.connectionStatus;
  final onReconnect = spec.onReconnect;
  final onCompleteLogin = spec.onCompleteLogin;
  final pagePadding = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
  return AppBar(
    centerTitle: false,
    toolbarHeight: UbaaTheme.appBarHeight(wide),
    automaticallyImplyLeading: false,
    // 根页标题与内容区左边界对齐，二级页标题紧跟返回箭头。
    titleSpacing: !atRoot ? 4 : pagePadding,
    title: ValueListenableBuilder<(FeatureSnapshot, String)?>(
      valueListenable: visiblePage,
      builder: (context, page, _) => Text(
        titleOverride ??
            (feature == FeatureId.schedule
                ? '课表'
                : feature != null
                ? (page?.$1.feature == feature ? page!.$2 : feature.title)
                : rootTitle),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
    leading: !atRoot
        ? IconButton(
            tooltip: backTooltip ? '返回' : null,
            onPressed: goBack,
            icon: const Icon(Icons.arrow_back),
          )
        : null,
    actions: <Widget>[
      if (connectionStatus != null || onCompleteLogin != null)
        UiConnectionStatusButton(
          status: connectionStatus,
          onReconnect: onReconnect,
          onCompleteLogin: onCompleteLogin,
        ),
      if (feature != null)
        ValueListenableBuilder<Map<FeatureId, Widget>>(
          valueListenable: slots,
          builder: (context, slots, _) {
            final slot = slots[feature];
            if (slot != null) return slot;
            if (uiFeatureRegistration(feature).toolbar.selectTerm) {
              // 文字按钮比日历图标更不易被误认为“选日期”。
              return Tooltip(
                message: '选择学期',
                child: TextButton.icon(
                  onPressed: selectTerm,
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.arrow_drop_down),
                  label: const Text('学期'),
                ),
              );
            }
            return const SizedBox.shrink();
          },
        ),
      syncStatus,
      if (trailingAction != null)
        Padding(
          padding: EdgeInsets.only(right: pagePadding),
          child: trailingAction,
        ),
    ],
  );
}
