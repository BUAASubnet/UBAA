import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../shared/loading.dart';
import '../../../theme.dart' show UbaaTheme;
import '../format.dart' show SystemCalendarSyncAccess;

/// 移动端「数据与同步」中的系统日历单向同步控制卡片。
class AgendaSystemCalendarCard extends StatelessWidget {
  const AgendaSystemCalendarCard({
    super.key,
    required this.access,
    this.onOpenNotifications,
    this.notificationsState,
    this.antiDoubleRingActive = false,
  });

  final SystemCalendarSyncAccess access;
  final VoidCallback? onOpenNotifications;
  final ValueListenable<NotificationState>? notificationsState;
  final bool antiDoubleRingActive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final listenable = notificationsState == null
        ? access.state
        : Listenable.merge([access.state, notificationsState!]);
    return ListenableBuilder(
      listenable: listenable,
      builder: (context, _) {
        final state = access.state.value;
        final effectiveAntiDoubleRing =
            notificationsState?.value.antiDoubleRingActive ??
            antiDoubleRingActive;
        final settings = state.settings;
        final enabled = settings.enabled;
        final busy = state.busy;
        final subtitle = _statusText(state);
        return Container(
          key: const ValueKey('agenda-system-calendar-card'),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: UbaaTheme.insetFill(colors),
            borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '单向同步到系统日历',
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color:
                                state.phase ==
                                        SystemCalendarSyncPhase
                                            .permissionDenied ||
                                    state.phase == SystemCalendarSyncPhase.error
                                ? colors.error
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch.adaptive(
                    key: const ValueKey('system-calendar-toggle'),
                    value: enabled,
                    onChanged: busy
                        ? null
                        : (next) => unawaited(access.setEnabled(next)),
                  ),
                ],
              ),
              if (state.phase == SystemCalendarSyncPhase.permissionDenied) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const ValueKey('system-calendar-open-settings'),
                    onPressed: busy
                        ? null
                        : () => unawaited(access.openAppSettings()),
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: const Text('前往系统设置'),
                  ),
                ),
              ],
              if (enabled) ...[
                const SizedBox(height: 10),
                Text(
                  '同步来源',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final source in SystemCalendarSource.values)
                      FilterChip(
                        key: ValueKey('system-calendar-source-${source.name}'),
                        label: Text(source.label),
                        selected: settings.sources.contains(source),
                        onSelected: busy
                            ? null
                            : (selected) {
                                final next = Set<SystemCalendarSource>.of(
                                  settings.sources,
                                );
                                if (selected) {
                                  next.add(source);
                                } else {
                                  next.remove(source);
                                }
                                unawaited(access.updateSources(next));
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          UbaaTheme.controlRadius,
                        ),
                        onTap: busy
                            ? null
                            : () => unawaited(
                                access.setIncludeCompleted(
                                  !settings.includeCompleted,
                                ),
                              ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Checkbox(
                                  key: const ValueKey(
                                    'system-calendar-include-completed',
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  value: settings.includeCompleted,
                                  onChanged: busy
                                      ? null
                                      : (value) => unawaited(
                                          access.setIncludeCompleted(
                                            value ?? false,
                                          ),
                                        ),
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    '包含已完成事项',
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey('system-calendar-sync-now'),
                      onPressed: busy
                          ? null
                          : () => unawaited(access.syncNow()),
                      icon: busy
                          ? const LoadingGlyph(dimension: 14)
                          : const Icon(Icons.sync, size: 16),
                      label: Text(busy ? '同步中' : '立即同步'),
                    ),
                  ],
                ),
                if (onOpenNotifications case final openNotifications?) ...[
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(
                        Icons.notifications_active_outlined,
                        size: 15,
                        color: colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          effectiveAntiDoubleRing
                              ? 'UBAA 本地提醒已开启，日历事件已自动静音防双响'
                              : '管理 UBAA 提醒',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                      TextButton(
                        key: const ValueKey(
                          'system-calendar-open-notifications',
                        ),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: openNotifications,
                        child: const Text('管理提醒'),
                      ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  static String _statusText(SystemCalendarSyncState state) {
    if (state.phase == SystemCalendarSyncPhase.syncing) {
      return '正在写入专属系统日历…';
    }
    if (state.phase == SystemCalendarSyncPhase.permissionDenied) {
      return state.errorMessage ?? '未获得系统日历权限，请在系统设置中开启';
    }
    if (state.phase == SystemCalendarSyncPhase.error) {
      return state.errorMessage ?? '同步失败，请稍后重试';
    }
    if (!state.settings.enabled) {
      return '写入独立「UBAA 日程」日历，不修改你原有的系统日历';
    }
    if (state.phase == SystemCalendarSyncPhase.synced) {
      final skipped = state.skippedCount > 0
          ? '，${state.skippedCount} 项时间未定已跳过'
          : '';
      return '已同步 ${state.syncedCount} 项到「UBAA 日程」$skipped';
    }
    return '开启后将随日程更新自动单向同步到「UBAA 日程」';
  }
}
