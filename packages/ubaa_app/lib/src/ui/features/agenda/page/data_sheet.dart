import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../shared/dialogs/sheet.dart' show UiSheetBody, UiInfoRow;
import '../../../shared/loading.dart';
import '../../../theme.dart' show UbaaTheme;
import '../cache_status.dart';
import '../format.dart' show SystemCalendarSyncAccess;
import 'system_calendar_card.dart';

/// 显示当前日程读取和同步状态，刷新由日程页发起。
class AgendaDataSheet extends StatelessWidget {
  const AgendaDataSheet({
    super.key,
    required this.data,
    required this.now,
    required this.available,
    required this.schoolRefreshing,
    required this.onRefreshSchool,
    required this.onImportSchedule,
    this.syncStatus,
    this.systemCalendar,
    this.onOpenNotifications,
    this.notificationsState,
    this.antiDoubleRingActive = false,
  });

  final AgendaQueryResult? data;
  final AgendaTime now;
  final bool available;
  final bool schoolRefreshing;
  final Future<void> Function() onRefreshSchool;
  final VoidCallback onImportSchedule;
  final Widget? syncStatus;
  final SystemCalendarSyncAccess? systemCalendar;
  final VoidCallback? onOpenNotifications;
  final ValueListenable<NotificationState>? notificationsState;
  final bool antiDoubleRingActive;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget section(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
      child: Text(
        text,
        style: theme.textTheme.labelMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
    Widget note(IconData icon, String text) =>
        UiInfoRow(icon: icon, text: text);
    final data = this.data;
    return UiSheetBody(
      title: '数据与同步',
      children: [
        if (syncStatus case final card?) ...[section('云端同步'), card],
        if (systemCalendar case final cal?) ...[
          section('系统日历'),
          AgendaSystemCalendarCard(
            access: cal,
            onOpenNotifications: onOpenNotifications,
            notificationsState: notificationsState,
            antiDoubleRingActive: antiDoubleRingActive,
          ),
        ],
        if (data != null &&
            data.sources.every((s) => s.observations.isEmpty)) ...[
          section('学校数据'),
          _emptySchoolData(theme),
        ] else if (data != null) ...[
          const SizedBox(height: 4),
          AgendaCacheStatus(sources: data.sources, now: now),
          if (data.schoolCacheFailure != null ||
              data.sources.any(
                (s) => s.observations.any((o) => !o.lastAttemptSucceeded),
              ))
            note(Icons.info_outline, '部分学校数据加载失败，已有事项仍可查看。'),
          if (data.sources.any(
            (s) =>
                s.feature == AgendaFeature.schedule &&
                (s.missingScopes.isNotEmpty || s.semesterImported != true),
          ))
            note(Icons.calendar_month_outlined, '课表尚未同步完整。'),
          if (data.sources.fold<int>(0, (sum, s) => sum + s.unprojectableCount)
              case final count when count > 0)
            note(Icons.info_outline, '有 $count 项学校事项时间不完整，未显示。'),
        ],
      ],
      primaryAction: FilledButton.icon(
        onPressed: available && !schoolRefreshing
            ? () => unawaited(onRefreshSchool())
            : null,
        icon: schoolRefreshing
            ? const LoadingGlyph(dimension: 16)
            : const Icon(Icons.refresh, size: 18),
        label: Text(schoolRefreshing ? '正在刷新' : '刷新学校日程'),
      ),
      actions: [
        OutlinedButton.icon(
          onPressed: available
              ? () {
                  Navigator.pop(context);
                  onImportSchedule();
                }
              : null,
          icon: const Icon(Icons.calendar_month_outlined, size: 18),
          label: const Text('刷新课表'),
        ),
      ],
    );
  }

  Widget _emptySchoolData(ThemeData theme) {
    final colors = theme.colorScheme;
    return Container(
      key: const ValueKey('agenda-school-empty'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          colors.tertiary.withValues(alpha: .08),
          colors.surfaceContainerLow,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: colors.tertiary.withValues(alpha: .15),
              shape: BoxShape.circle,
            ),
            child: schoolRefreshing
                ? Padding(
                    padding: const EdgeInsets.all(10),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.4,
                      color: colors.tertiary,
                    ),
                  )
                : Icon(
                    Icons.cloud_download_outlined,
                    size: 22,
                    color: colors.tertiary,
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  schoolRefreshing ? '正在获取学校数据' : '还没有学校数据',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '课程、考试、作业需要先从学校刷新一次。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class AgendaDataNotice extends StatelessWidget {
  const AgendaDataNotice({super.key, required this.data, required this.onOpen});

  final AgendaQueryResult? data;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final data = this.data;
    final noSchool =
        data != null && data.sources.every((s) => s.observations.isEmpty);
    // 只有发生真实缓存故障或请求失败时视为降级；未观测/假日/未翻页不误报。
    final degraded =
        data != null &&
        (data.schoolCacheFailure != null ||
            data.sources.any(
              (s) => s.observations.any((o) => !o.lastAttemptSucceeded),
            ));
    // 正常状态与未观测/仅缓存状态不占位提示，详情在「数据与同步」里。
    final warn = noSchool || degraded;
    if (!warn) return const SizedBox.shrink();
    final text = noSchool ? '学校事项待刷新' : '部分学校数据更新失败';
    final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, 4, gutter, 0),
      child: Material(
        color: colors.tertiaryContainer.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        child: InkWell(
          key: const ValueKey('agenda-data-notice'),
          borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
          onTap: onOpen,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.info_outline,
                  size: 16,
                  color: colors.onTertiaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onTertiaryContainer,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
