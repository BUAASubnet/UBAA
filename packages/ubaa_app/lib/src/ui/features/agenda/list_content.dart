import '../../common/agenda_colors.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'calendar_values.dart';
import 'format.dart';
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../theme.dart';

/// 列表分组标题：今天/明天/昨天优先，其余显示「11月5日 周四」。
String agendaDayLabel(DateTime day, DateTime now) {
  final today = agendaDay(now);
  final diff = agendaDay(day).difference(today).inDays;
  final date = agendaMonthDayWeek(day);
  return switch (diff) {
    0 => '今天 · $date',
    1 => '明天 · $date',
    -1 => '昨天 · $date',
    _ => date,
  };
}

typedef AgendaListOptions = ({
  Widget? Function(AgendaEntry)? signinAction,
  VoidCallback? onCreate,
  bool busy,

  /// 月视图选中某天时，空日只显示一行说明，新建入口由悬浮按钮承担。
  String? compactEmpty,

  /// 正在搜索时，空结果提示没找到并提供清除搜索，而不是引导新建。
  String search,
  VoidCallback? onClearSearch,

  /// 已启用筛选条件导致空结果时，提供一键重置筛选。
  bool filtered,
  VoidCallback? onResetFilters,
});

List<Widget> agendaListSlivers({
  required BuildContext context,
  required List<AgendaEntry> entries,
  required List<AgendaEntry> allEntries,
  required DateTime now,
  required ValueChanged<AgendaEntry> onOpen,
  required void Function(AgendaEntry, bool) onComplete,
  AgendaListOptions options = (
    signinAction: null,
    onCreate: null,
    busy: false,
    compactEmpty: null,
    search: '',
    onClearSearch: null,
    filtered: false,
    onResetFilters: null,
  ),
}) {
  final (
    :signinAction,
    :onCreate,
    :busy,
    :compactEmpty,
    :search,
    :onClearSearch,
    :filtered,
    :onResetFilters,
  ) = options;
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
  if (entries.isEmpty && compactEmpty != null) {
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(gutter, 16, gutter, 8),
        sliver: SliverToBoxAdapter(
          child: Text(
            compactEmpty,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ),
    ];
  }
  if (entries.isEmpty) {
    final searching = search.trim().isNotEmpty;
    return [
      SliverFillRemaining(
        hasScrollBody: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 64),
          child: searching
              ? UiStatePanel.noMatches(
                  title: '没有找到「${search.trim()}」',
                  detail: '只搜索当前时间范围内的标题、备注和地点',
                  action: '清除搜索',
                  onReset: onClearSearch,
                )
              : filtered
              ? UiStatePanel(
                  icon: Icons.filter_alt_off_outlined,
                  title: '没有符合筛选的事项',
                  detail: '重置筛选条件可查看全部日程与待办',
                  action: '重置筛选',
                  actionIcon: Icons.restart_alt,
                  onAction: onResetFilters,
                )
              : UiStatePanel(
                  icon: Icons.wb_twilight_rounded,
                  title: '这段时间没有安排',
                  detail: '可新建日程或待办',
                  action: '新建事项',
                  actionIcon: Icons.add,
                  onAction: onCreate,
                ),
        ),
      ),
    ];
  }
  final groups = <String, List<AgendaEntry>>{};
  final dates = <AgendaEntry, DateTime?>{};
  final adjustMidnight = UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
    context,
  );
  for (final entry in entries) {
    final date = dates[entry] = agendaEntryDate(
      entry,
      adjustMidnight: adjustMidnight,
    );
    final overdue =
        !entry.completed &&
        entry.timing.kind == AgendaTimingKind.deadline &&
        agendaCachedValue(entry.timing.due)?.isBefore(now) == true;
    final key = overdue
        ? '逾期待办'
        : date == null
        ? '无日期'
        : agendaDate(date);
    (groups[key] ??= []).add(entry);
  }
  final keys = groups.keys.toList()
    ..sort(
      (a, b) => a == '逾期待办'
          ? -1
          : b == '逾期待办'
          ? 1
          : a.compareTo(b),
    );
  final rowsByDay = {
    for (final day in keys)
      day: agendaAttachSignins(
        groups[day]!..sort((a, b) {
          final allA = a.timing.kind == AgendaTimingKind.allDay;
          final allB = b.timing.kind == AgendaTimingKind.allDay;
          if (allA != allB) return allA ? -1 : 1;
          final dateA = dates[a], dateB = dates[b];
          return dateA == null
              ? (dateB == null ? 0 : -1)
              : (dateB == null ? 1 : dateA.compareTo(dateB));
        }),
      ),
  };
  final todayKey = agendaDate(agendaDay(now));
  final conflictIndex = AgendaCourseConflictIndex(allEntries);
  final headerHeight = MediaQuery.textScalerOf(context).scale(16) + 28;
  final dayStyle = (
    todayKey: todayKey,
    now: now,
    colors: colors,
    style: theme.textTheme.titleSmall!,
    headerHeight: headerHeight,
    gutter: gutter,
    conflictIndex: conflictIndex,
  );
  final callbacks = (
    onOpen: onOpen,
    onComplete: onComplete,
    signinAction: signinAction,
    busy: busy,
  );
  return [
    // 每天的标题与事项成组：标题只在本组内吸顶，被下一天的标题顶走，不在顶部层层叠起。
    for (final day in keys)
      _agendaDayGroup(day, rowsByDay[day]!, dayStyle, callbacks),
  ];
}

typedef _AgendaDayStyle = ({
  String todayKey,
  DateTime now,
  ColorScheme colors,
  TextStyle style,
  double headerHeight,
  double gutter,
  AgendaCourseConflictIndex conflictIndex,
});

typedef _AgendaDayCallbacks = ({
  ValueChanged<AgendaEntry> onOpen,
  void Function(AgendaEntry, bool) onComplete,
  Widget? Function(AgendaEntry)? signinAction,
  bool busy,
});

Widget _agendaDayGroup(
  String day,
  List<(AgendaEntry, AgendaEntry?)> rows,
  _AgendaDayStyle dayStyle,
  _AgendaDayCallbacks callbacks,
) => SliverMainAxisGroup(
  slivers: [
    SliverPersistentHeader(
      pinned: true,
      delegate: _AgendaDayHeader(
        label: day == '逾期待办' || day == '无日期'
            ? day
            : agendaDayLabel(agendaParseDay(day)!, dayStyle.now),
        count: rows.length,
        overdue: day == '逾期待办',
        today: day == dayStyle.todayKey,
        colors: dayStyle.colors,
        style: dayStyle.style,
        height: dayStyle.headerHeight,
        gutter: dayStyle.gutter,
      ),
    ),
    SliverPadding(
      padding: EdgeInsets.fromLTRB(dayStyle.gutter, 0, dayStyle.gutter, 8),
      sliver: SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final (entry, signin) = rows[index];
          return AgendaEntryTile(
            entry: entry,
            now: dayStyle.now,
            signinAction: callbacks.signinAction?.call(signin ?? entry),
            conflicts: dayStyle.conflictIndex.forEntry(entry),
            onOpen: () => callbacks.onOpen(entry),
            busy: callbacks.busy,
            onComplete: (value) => callbacks.onComplete(entry, value),
          );
        },
      ),
    ),
  ],
);

class _AgendaDayHeader extends SliverPersistentHeaderDelegate {
  _AgendaDayHeader({
    required this.label,
    required this.count,
    required this.overdue,
    required this.today,
    required this.colors,
    required this.style,
    required this.height,
    required this.gutter,
  });
  final String label;
  final int count;
  final bool overdue, today;
  final ColorScheme colors;
  final TextStyle style;
  final double height, gutter;
  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;
  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final accent = overdue
        ? colors.error
        : today
        ? colors.primary
        : colors.onSurfaceVariant;
    return SizedBox.expand(
      child: ColoredBox(
        color: colors.surface,
        child: Padding(
          padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 4),
          child: Row(
            children: [
              if (today || overdue)
                Container(
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(right: 8),
                  decoration: BoxDecoration(
                    color: accent,
                    shape: BoxShape.circle,
                  ),
                ),
              Expanded(
                child: Text(
                  label,
                  style: style.copyWith(
                    color: accent,
                    fontWeight: today || overdue
                        ? FontWeight.w500
                        : FontWeight.w400,
                  ),
                ),
              ),
              Text(
                '$count 项',
                style: style.copyWith(
                  color: colors.outline,
                  fontSize: 12,
                  fontWeight: FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  bool shouldRebuild(_AgendaDayHeader oldDelegate) =>
      label != oldDelegate.label ||
      count != oldDelegate.count ||
      today != oldDelegate.today ||
      colors != oldDelegate.colors ||
      height != oldDelegate.height ||
      gutter != oldDelegate.gutter ||
      style != oldDelegate.style;
}

/// 来源色：自建事项用用户颜色，课程按课程分色，其余学校事项按来源区分。
Color agendaSourceColor(AgendaEntry entry, ColorScheme colors) =>
    uiAgendaSourceColor(
      entry.school == null
          ? null
          : agendaFeatureId(entry.school!.navigation.feature),
      colors,
      title: agendaTitle(entry),
      customColor: entry.local?.content.color,
    );

IconData agendaSourceIcon(AgendaEntry entry) => entry.local != null
    ? (entry.local!.content.kind == AgendaKind.task
          ? Icons.check_circle_outline
          : Icons.event_note_outlined)
    : switch (entry.school?.navigation.feature) {
        AgendaFeature.schedule => Icons.menu_book_outlined,
        AgendaFeature.spoc || AgendaFeature.judge => Icons.assignment_outlined,
        AgendaFeature.exam => Icons.edit_note_outlined,
        AgendaFeature.bykc => Icons.theater_comedy_outlined,
        AgendaFeature.cgyy => Icons.meeting_room_outlined,
        _ => Icons.notifications_none_outlined,
      };

class AgendaEntryTile extends StatelessWidget {
  const AgendaEntryTile({
    super.key,
    required this.entry,
    required this.onOpen,
    required this.onComplete,
    this.now,
    this.conflicts = const [],
    this.busy = false,
    this.signinAction,
  });
  final AgendaEntry entry;
  final DateTime? now;
  final List<AgendaEntry> conflicts;
  final VoidCallback onOpen;
  final ValueChanged<bool> onComplete;
  final bool busy;
  final Widget? signinAction;

  String _entryMeta(String? location) {
    final course = entry.local?.content.courseName?.trim();
    return [
      if (course != null && course.isNotEmpty) course,
      if (location?.isNotEmpty == true) location!,
      agendaSource(entry),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final color = agendaSourceColor(entry, colors);
    final location = entry.local?.content.location ?? entry.school?.location;
    final label = entry.hidden
        ? '已隐藏'
        : entry.completed
        ? '已完成'
        : entry.school?.statusLabel;
    final start = agendaCachedStart(entry), end = agendaCachedEnd(entry);
    final due = agendaCachedValue(entry.timing.due);
    final displayDue = agendaDisplayDue(
      entry,
      adjustMidnight: UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
        context,
      ),
    );
    final ended =
        now != null &&
        (entry.completed ||
            entry.school?.statusLabel == '已结束' ||
            (end != null && end.isBefore(now!)) ||
            (end == null &&
                due != null &&
                due.isBefore(now!) &&
                entry.completed));
    final checkable =
        !(entry.school?.navigation.feature == AgendaFeature.schedule ||
            entry.school?.navigation.feature == AgendaFeature.exam);
    final (String top, String? bottom) = switch (entry.timing.kind) {
      AgendaTimingKind.allDay => ('全天', null),
      AgendaTimingKind.deadline when displayDue != null => (
        agendaHm(displayDue),
        '截止',
      ),
      _ when start != null => (
        agendaHm(start),
        end == null ? null : agendaHm(end),
      ),
      _ => ('—', null),
    };
    final meta = _entryMeta(location);
    final dimFactor = ended ? .55 : 1.0;
    Color dim(Color value) =>
        ended ? value.withValues(alpha: value.a * dimFactor) : value;
    final accentColor = dim(color);
    final primaryTextColor = dim(colors.onSurface);
    final mutedTextColor = dim(colors.onSurfaceVariant);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildTimeColumn(
            context,
            theme,
            top,
            bottom,
            primaryTextColor,
            mutedTextColor,
          ),
          Expanded(
            child: Material(
              color: Color.alphaBlend(
                color.withValues(alpha: ended ? .04 : .07),
                colors.surfaceContainerLow,
              ),
              borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onOpen,
                onLongPress: onOpen,
                child: Stack(
                  children: [
                    Positioned(
                      left: 0,
                      top: 10,
                      bottom: 10,
                      width: 4,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: accentColor,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: _buildCardBody(
                              theme,
                              colors,
                              meta,
                              accentColor,
                              primaryTextColor,
                              mutedTextColor,
                              dim,
                            ),
                          ),
                          _buildTrailing(
                            colors,
                            checkable,
                            ended,
                            label,
                            accentColor,
                            mutedTextColor,
                            dim,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTimeColumn(
    BuildContext context,
    ThemeData theme,
    String top,
    String? bottom,
    Color primaryTextColor,
    Color mutedTextColor,
  ) => SizedBox(
    // 时间列随字号变宽，超出上限时整体缩小，不把“09:50”折成两行。
    width: MediaQuery.textScalerOf(context).scale(48).clamp(48, 96),
    child: Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              top,
              maxLines: 1,
              style: theme.textTheme.labelLarge?.copyWith(
                color: primaryTextColor,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (bottom != null)
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                bottom,
                maxLines: 1,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: mutedTextColor,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _buildCardBody(
    ThemeData theme,
    ColorScheme colors,
    String meta,
    Color accentColor,
    Color primaryTextColor,
    Color mutedTextColor,
    Color Function(Color) dim,
  ) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          agendaTitle(entry),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            color: primaryTextColor,
            fontWeight: FontWeight.w500,
            height: 1.35,
            decoration: entry.completed ? TextDecoration.lineThrough : null,
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Icon(agendaSourceIcon(entry), size: 14, color: accentColor),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: mutedTextColor,
                ),
              ),
            ),
          ],
        ),
        if (entry.note?.isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              entry.note!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: primaryTextColor,
              ),
            ),
          ),
        if (conflicts.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              '与课程重叠：${conflicts.map(agendaTitle).toSet().join('、')}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: dim(colors.error),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _buildTrailing(
    ColorScheme colors,
    bool checkable,
    bool ended,
    String? label,
    Color accentColor,
    Color mutedTextColor,
    Color Function(Color) dim,
  ) => Padding(
    padding: const EdgeInsets.only(right: 4),
    child: signinAction != null
        ? Padding(
            padding: const EdgeInsets.only(right: 8),
            child: signinAction!,
          )
        : checkable
        ? Checkbox(
            value: entry.completed,
            shape: const CircleBorder(),
            fillColor: ended
                ? WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? dim(colors.primary)
                        : null,
                  )
                : null,
            side: ended ? BorderSide(color: mutedTextColor, width: 2) : null,
            onChanged: busy ? null : (value) => onComplete(value!),
          )
        : label?.isNotEmpty == true && label != agendaSource(entry)
        ? Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _StatusPill(label: label!, color: accentColor),
          )
        : const SizedBox.shrink(),
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label, required this.color});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) => UiTag(label, color: color);
}
