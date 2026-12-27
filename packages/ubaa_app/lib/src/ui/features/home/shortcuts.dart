import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../app/navigation/shell_utility.dart' show ShellUtility;
import '../../shared/dialogs/sheet.dart' show UiSheetBody, showUiSheet;
import '../../shared/feature_catalog.dart' show uiFeatureIcon;

/// 未传入注入态时构建默认的首页快照载体。
HomeState uiDefaultHomeState(Clock? homeClock) {
  final now = (homeClock ?? clock).now();
  return HomeState(
    now: now,
    projected: true,
    schedule: HomeScheduleState(
      date: homeDateKey(homeCampusTime(now)),
      slot: const SlotState<ReadResult<BridgeTodaySchedule>>(),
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
  for (final utility in ShellUtility.visibleCampusServices(
    scope: scope,
    cloudPrint: hasCloudPrint,
    dormitory: hasDormitory,
    finance: hasFinance,
    healthCloud: hasHealthCloud,
    repair: hasRepair,
  ))
    if (utility.campusEntry case final entry?)
      HomeShortcutItem(
        id: utility.wireName!,
        title: utility.title,
        shortTitle: utility.shortTitle,
        icon: entry.icon,
        onTap: () => onOpenUtility(utility),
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
  final byId = {for (final item in available) item.id: item};
  final selected = <String>[
    for (final id in selectedIds)
      if (byId.containsKey(id)) id,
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

        final full = selected.length >= 4;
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
            if (selected.isNotEmpty) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final id in selected)
                    if (byId[id] case final item?)
                      InputChip(
                        avatar: Icon(item.icon, size: 16),
                        label: Text(item.shortTitle),
                        onDeleted: () => toggle(id),
                      ),
                ],
              ),
              const SizedBox(height: 12),
              const Divider(height: 1),
              const SizedBox(height: 4),
            ],
            for (final item in available)
              Builder(
                builder: (_) {
                  final isSelected = selected.contains(item.id);
                  final canToggle = isSelected || !full;
                  return ListTile(
                    key: ValueKey('shortcut-option-${item.id}'),
                    contentPadding: EdgeInsets.zero,
                    enabled: canToggle,
                    leading: Icon(item.icon),
                    title: Text(item.title),
                    subtitle: item.shortTitle != item.title
                        ? Text(item.shortTitle)
                        : null,
                    trailing: Checkbox(
                      value: isSelected,
                      onChanged: canToggle ? (_) => toggle(item.id) : null,
                    ),
                    onTap: canToggle ? () => toggle(item.id) : null,
                  );
                },
              ),
          ],
        );
      },
    ),
  );
}
