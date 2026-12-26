import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../app/navigation/shell_utility.dart' show ShellUtility;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feature_catalog.dart' show uiFeatureIcon;
import '../health_cloud/view.dart' show healthCloudTitle;

/// 未传入注入态时构建默认的首页快照载体。
HomeState uiDefaultHomeState(
  Clock? homeClock,
  Map<FeatureId, FeatureSnapshot> snapshots,
) {
  final now = (homeClock ?? clock).now();
  return HomeState(
    now: now,
    sources: snapshots,
    projected: true,
    schedule: HomeScheduleState(
      date: homeDateKey(homeCampusTime(now)),
      snapshot: snapshots[FeatureId.schedule]!,
    ),
  );
}

/// 快捷入口下方的短名称：去掉“查询”“预约”等后缀，四个并排不截断。
String uiQuickEntryLabel(FeatureId feature) {
  final title = feature.title;
  for (final suffix in const ['查询', '预约']) {
    if (title.length > 2 && title.endsWith(suffix)) {
      return title.substring(0, title.length - suffix.length);
    }
  }
  return title;
}

/// 首页快捷入口条目：可指向功能页或校园生活直达服务。
class HomeShortcutItem {
  const HomeShortcutItem({
    required this.id,
    required this.title,
    required this.shortTitle,
    required this.icon,
    required this.onTap,
  });

  final String id;
  final String title;
  final String shortTitle;
  final IconData icon;
  final VoidCallback onTap;
}

/// 按学生类别返回固定的默认 4 项首页快捷入口编号。
List<String> defaultHomeShortcutIds(AccountScope scope) =>
    const [
          FeatureId.schedule,
          FeatureId.bykc,
          FeatureId.classroom,
          FeatureId.grades,
          FeatureId.exam,
        ]
        .where((f) => featureAudience(f).matches(scope))
        .take(4)
        .map((f) => f.name)
        .toList(growable: false);

/// 构建当前账号在首页快捷入口中可选择的全量功能与校园服务列表。
List<HomeShortcutItem> buildHomeShortcutOptions({
  required AccountScope scope,
  required ValueChanged<FeatureId> onFeatureTap,
  required ValueChanged<ShellUtility> onOpenUtility,
  bool hasCloudPrint = false,
  bool hasDormitory = false,
  bool hasFinance = false,
  bool hasHealthCloud = false,
  bool hasRepair = false,
}) => [
  for (final feature in FeatureId.values)
    if (featureAudience(feature).matches(scope))
      HomeShortcutItem(
        id: feature.name,
        title: feature.title,
        shortTitle: uiQuickEntryLabel(feature),
        icon: uiFeatureIcon(feature),
        onTap: () => onFeatureTap(feature),
      ),
  HomeShortcutItem(
    id: 'ihome',
    title: 'iHome',
    shortTitle: 'iHome',
    icon: Icons.forum_outlined,
    onTap: () => onOpenUtility(ShellUtility.ihome),
  ),
  if (hasRepair)
    HomeShortcutItem(
      id: 'repair',
      title: '随手拍',
      shortTitle: '随手拍',
      icon: Icons.build_outlined,
      onTap: () => onOpenUtility(ShellUtility.repair),
    ),
  HomeShortcutItem(
    id: 'bhpan',
    title: '云盘',
    shortTitle: '云盘',
    icon: Icons.cloud_outlined,
    onTap: () => onOpenUtility(ShellUtility.bhpan),
  ),
  if (hasCloudPrint)
    HomeShortcutItem(
      id: 'cloud_print',
      title: '图书馆云打印',
      shortTitle: '云打印',
      icon: Icons.print_outlined,
      onTap: () => onOpenUtility(ShellUtility.cloudPrint),
    ),
  if (hasDormitory)
    HomeShortcutItem(
      id: 'dormitory',
      title: '宿舍查询',
      shortTitle: '宿舍',
      icon: Icons.home_outlined,
      onTap: () => onOpenUtility(ShellUtility.dormitory),
    ),
  if (hasFinance)
    HomeShortcutItem(
      id: 'finance',
      title: '财务查询',
      shortTitle: '财务',
      icon: Icons.account_balance_wallet_outlined,
      onTap: () => onOpenUtility(ShellUtility.finance),
    ),
  if (hasHealthCloud && scope.academic != StudentKind.graduate)
    HomeShortcutItem(
      id: 'health_cloud',
      title: healthCloudTitle,
      shortTitle: healthCloudTitle,
      icon: Icons.monitor_heart_outlined,
      onTap: () => onOpenUtility(ShellUtility.healthCloud),
    ),
];

/// 解析当前可见的首页快捷入口列表（最多 4 项）；未配置或全部被过滤时回落默认。
List<HomeShortcutItem> resolveHomeShortcuts({
  required String? savedRaw,
  required AccountScope scope,
  required List<HomeShortcutItem> available,
}) {
  final byId = {for (final item in available) item.id: item};
  final raw = savedRaw?.trim() ?? '';
  final resolved = <HomeShortcutItem>[];
  if (raw.isNotEmpty) {
    final seen = <String>{};
    for (final part in raw.split(',')) {
      final id = part.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final item = byId[id];
      if (item != null) resolved.add(item);
      if (resolved.length == 4) break;
    }
    if (resolved.isNotEmpty) return resolved;
  }
  for (final id in defaultHomeShortcutIds(scope)) {
    final item = byId[id];
    if (item != null) resolved.add(item);
  }
  return resolved;
}

/// 弹出“自定义快捷入口”面板：支持从全量功能与校园服务中选最多 4 项，或恢复默认。
Future<void> showHomeShortcutsSheet(
  BuildContext context, {
  required List<HomeShortcutItem> available,
  required List<String> selectedIds,
  required ValueChanged<String> onSaveRaw,
}) {
  final selected = <String>[
    for (final id in selectedIds)
      if (available.any((item) => item.id == id)) id,
  ];
  return showUiSheet<void>(
    context,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setModalState) {
        void toggle(String id) {
          setModalState(() {
            if (selected.contains(id)) {
              selected.remove(id);
            } else if (selected.length < 4) {
              selected.add(id);
            }
          });
        }

        return UiSheetBody(
          title: '自定义快捷入口',
          subtitle: '已选 ${selected.length}/4 项（最多 4 项）',
          closeTooltip: '关闭',
          primaryAction: FilledButton(
            onPressed: selected.isEmpty
                ? null
                : () {
                    onSaveRaw(selected.join(','));
                    Navigator.of(context).pop();
                  },
            child: const Text('保存'),
          ),
          actions: [
            OutlinedButton(
              onPressed: () {
                onSaveRaw('');
                Navigator.of(context).pop();
              },
              child: const Text('恢复默认'),
            ),
          ],
          children: [
            for (final item in available)
              ListTile(
                key: ValueKey('shortcut-option-${item.id}'),
                leading: Icon(item.icon),
                title: Text(item.title),
                subtitle: item.shortTitle != item.title
                    ? Text(item.shortTitle)
                    : null,
                trailing: Checkbox(
                  value: selected.contains(item.id),
                  onChanged: selected.contains(item.id) || selected.length < 4
                      ? (_) => toggle(item.id)
                      : null,
                ),
                onTap: () => toggle(item.id),
              ),
          ],
        );
      },
    ),
  );
}
