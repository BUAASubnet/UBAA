import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../../store/resource_keys.dart';
import '../../../store/resource_slot.dart';
import '../../../store/resource_store.dart';
import '../../common/error_card.dart' show FriendlyErrorCard;
import '../../common/slot_visibility_scope.dart';
import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/dialogs/sheet.dart';
import '../../shared/layout/seven_day_grid.dart';
import '../../shared/schedule_values.dart' show uiWeekdays;
import '../../shared/text.dart' show uiNonBlank, uiTimeRange;
import '../schedule/colors.dart' show ScheduleCourseColors;
import 'content.dart' show uiClassroomCampusName, uiClassroomFormatDate;

typedef ClassroomOpenCallback =
    void Function({
      required int campus,
      required String floorName,
      required ClassroomInfo room,
      required DateTime date,
    });

/// 将任意日期归一到所在周的周一，保证同周不同日期共享同一个动态槽位。
DateTime uiClassroomWeekMonday(DateTime date) => DateTime(
  date.year,
  date.month,
  date.day - (date.weekday - DateTime.monday),
);

Future<void> showClassroomDetailSheet(
  BuildContext context, {
  required ResourceStore store,
  required int campus,
  required String floorName,
  required ClassroomInfo room,
  required DateTime initialDate,
}) => showUiSheet<void>(
  context,
  enableDrag: false,
  dialogWidth: 740,
  builder: (_) => _ClassroomDetailSheet(
    store: store,
    campus: campus,
    floorName: floorName,
    room: room,
    initialDate: DateTime(initialDate.year, initialDate.month, initialDate.day),
  ),
);

class _ClassroomDetailSheet extends StatefulWidget {
  const _ClassroomDetailSheet({
    required this.store,
    required this.campus,
    required this.floorName,
    required this.room,
    required this.initialDate,
  });

  final ResourceStore store;
  final int campus;
  final String floorName;
  final ClassroomInfo room;
  final DateTime initialDate;

  @override
  State<_ClassroomDetailSheet> createState() => _ClassroomDetailSheetState();
}

class _ClassroomDetailSheetState extends State<_ClassroomDetailSheet> {
  final _colors = ScheduleCourseColors();
  late final DateTime _initialWeekMonday;
  late DateTime _weekMonday;
  late ResourceSlot<ReadResult<ClassroomDetail>> _slot;

  ClassroomDetailKey get _key => ClassroomDetailKey(
    campus: widget.campus,
    floorId: widget.room.floorId,
    roomId: widget.room.id,
    date: uiClassroomFormatDate(_weekMonday),
  );

  @override
  void initState() {
    super.initState();
    _initialWeekMonday = uiClassroomWeekMonday(widget.initialDate);
    _weekMonday = _initialWeekMonday;
    _slot = widget.store.dynamicSlot<ReadResult<ClassroomDetail>>(_key);
    unawaited(_ensureLoaded());
  }

  @override
  void didUpdateWidget(covariant _ClassroomDetailSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.store, widget.store)) {
      _slot = widget.store.dynamicSlot<ReadResult<ClassroomDetail>>(_key);
      unawaited(_ensureLoaded());
    }
  }

  Future<void> _ensureLoaded() {
    final state = _slot.value;
    if (!state.hasData || _slot.isStale(clock.now())) {
      return widget.store.refreshDynamicSlot<ReadResult<ClassroomDetail>>(
        _key,
        userInitiated: false,
        forceRefresh: false,
      );
    }
    return Future<void>.value();
  }

  Future<void> _refresh() =>
      widget.store.refreshDynamicSlot<ReadResult<ClassroomDetail>>(
        _key,
        userInitiated: true,
        forceRefresh: true,
      );

  void _shiftTo(DateTime monday) {
    final normalized = uiClassroomWeekMonday(monday);
    if (normalized == _weekMonday) return;
    setState(() {
      _weekMonday = normalized;
      _slot = widget.store.dynamicSlot<ReadResult<ClassroomDetail>>(_key);
    });
    unawaited(_ensureLoaded());
  }

  void _shiftWeek(int days) => _shiftTo(
    DateTime(_weekMonday.year, _weekMonday.month, _weekMonday.day + days),
  );

  String _subtitle(ClassroomDetail? detail) {
    final campusFallback = const {1, 2, 3}.contains(widget.campus)
        ? '${uiClassroomCampusName(widget.campus)}校区'
        : uiClassroomCampusName(widget.campus);
    final campus = uiNonBlank(detail?.campusName) ?? campusFallback;
    final building =
        uiNonBlank(detail?.buildingName) ?? uiNonBlank(widget.floorName);
    final capacity = detail?.capacity;
    return [
      campus,
      ?building,
      if (capacity != null && capacity > 0) '容量 $capacity人',
    ].join(' · ');
  }

  String _weekTitle(ClassroomDetail? detail) {
    final label = uiNonBlank(detail?.weekLabel);
    if (label != null) return label;
    final end = DateTime(
      _weekMonday.year,
      _weekMonday.month,
      _weekMonday.day + 6,
    );
    String mmdd(DateTime d) =>
        '${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
    return '${mmdd(_weekMonday)}-${mmdd(end)}';
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final isDialog = uiInSheetDialog(context);
    final sheetHeight = isDialog
        ? math.min(size.height * .82, 720.0)
        : size.height * .86;
    final isInitialWeek = _weekMonday == _initialWeekMonday;

    return SlotVisibilityScope(
      slots: [_slot],
      child: ValueListenableBuilder<SlotState<ReadResult<ClassroomDetail>>>(
        valueListenable: _slot,
        builder: (context, state, _) {
          final detail = state.data?.data;
          final roomName = uiNonBlank(detail?.roomName) ?? widget.room.name;
          final subtitle = _subtitle(detail);
          return SizedBox(
            height: sheetHeight,
            child: SafeArea(
              top: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(
                    context,
                    roomName: roomName,
                    subtitle: subtitle,
                    busy: state.isBusy,
                  ),
                  _buildWeekSwitcher(
                    context,
                    weekTitle: _weekTitle(detail),
                    showReset: !isInitialWeek,
                  ),
                  if (state.isBusy && detail != null)
                    const LinearProgressIndicator(minHeight: 2)
                  else
                    Divider(
                      height: 1,
                      color: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: .5),
                    ),
                  Expanded(
                    child: _buildBody(
                      context,
                      state: state,
                      roomName: roomName,
                      subtitle: subtitle,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context, {
    required String roomName,
    required String subtitle,
    required bool busy,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 14, 10, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  roomName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('classroom-detail-refresh'),
            tooltip: '刷新',
            onPressed: busy ? null : () => unawaited(_refresh()),
            icon: const Icon(Icons.refresh, size: 20),
          ),
          IconButton(
            key: const ValueKey('classroom-detail-close'),
            tooltip: '关闭',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekSwitcher(
    BuildContext context, {
    required String weekTitle,
    required bool showReset,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: .45),
              ),
            ),
            child: Row(
              children: [
                IconButton(
                  key: const ValueKey('classroom-detail-prev-week'),
                  tooltip: '上一周',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _shiftWeek(-7),
                  icon: const Icon(Icons.chevron_left),
                ),
                Expanded(
                  child: Text(
                    weekTitle,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('classroom-detail-next-week'),
                  tooltip: '下一周',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => _shiftWeek(7),
                  icon: const Icon(Icons.chevron_right),
                ),
              ],
            ),
          ),
          if (showReset)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton.icon(
                key: const ValueKey('classroom-detail-reset-week'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 2,
                  ),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _shiftTo(_initialWeekMonday),
                icon: const Icon(Icons.today_outlined, size: 15),
                label: const Text('回到查询周'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody(
    BuildContext context, {
    required SlotState<ReadResult<ClassroomDetail>> state,
    required String roomName,
    required String subtitle,
  }) {
    final detail = state.data?.data;
    if (detail == null) {
      if (!state.isBusy && state.issue != null) {
        return Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: FriendlyErrorCard(
                error: state.issue!,
                feature: FeatureId.classroom.wireName,
                onRetry: () => unawaited(_refresh()),
              ),
            ),
          ),
        );
      }
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 12),
            Text('正在加载教室课表…'),
          ],
        ),
      );
    }

    final Widget content;
    if (detail.sessions.isEmpty) {
      content = LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: const Center(
              child: UiStatePanel(
                icon: Icons.event_available_outlined,
                title: '本周暂无排课或借用记录',
                detail: '可切换前后周查看更多安排',
                compact: true,
              ),
            ),
          ),
        ),
      );
    } else {
      final dayDates = _resolveWeekDates(detail.weekdays, _weekMonday);
      final activeDateKey = uiClassroomFormatDate(widget.initialDate);
      final activeIndex = dayDates.indexWhere(
        (date) => uiClassroomFormatDate(date) == activeDateKey,
      );
      final activeDay = activeIndex >= 0 ? activeIndex : null;
      final location = [
        roomName,
        if (subtitle.isNotEmpty) subtitle,
      ].join(' · ');

      content = _ClassroomWeeklyGrid(
        colors: _colors,
        sessions: detail.sessions,
        dates: dayDates,
        activeDay: activeDay,
        location: location,
      );
    }

    if (!state.isBusy && state.issue != null) {
      final colors = Theme.of(context).colorScheme;
      return Column(
        children: [
          Container(
            key: const ValueKey('classroom-detail-stale-error'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            color: colors.errorContainer.withValues(alpha: .65),
            child: Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: colors.onErrorContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '刷新失败，当前显示上次课表',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.onErrorContainer,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => unawaited(_refresh()),
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
          Expanded(child: content),
        ],
      );
    }

    return content;
  }
}

class _ClassroomWeeklyGrid extends StatelessWidget {
  const _ClassroomWeeklyGrid({
    required this.colors,
    required this.sessions,
    required this.dates,
    required this.activeDay,
    required this.location,
  });

  final ScheduleCourseColors colors;
  final List<ClassroomCourseSession> sessions;
  final List<DateTime> dates;
  final int? activeDay;
  final String location;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final brightness = theme.brightness;
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;

    colors.register([
      for (final session in sessions)
        CourseClass(courseCode: '', courseName: session.name),
    ]);

    final times = _classroomSectionTimes;
    final blocks = <_ClassroomSessionBlock>[];
    var periods = math.max(14, times.length);
    for (var day = 1; day <= 7; day++) {
      final daySessions =
          sessions.where((session) => session.weekday == day).toList()
            ..sort((a, b) => a.startSection.compareTo(b.startSection));
      for (final session in daySessions) {
        final begin = session.startSection.clamp(1, 99).toInt();
        final count = session.sectionCount < 1 ? 1 : session.sectionCount;
        final end = begin + count - 1;
        periods = math.max(periods, end);
        if (blocks.isNotEmpty &&
            blocks.last.day == day &&
            begin <= blocks.last.end) {
          blocks.last.end = math.max(blocks.last.end, end);
          blocks.last.sessions.add(session);
        } else {
          blocks.add(_ClassroomSessionBlock(day, begin, end, [session]));
        }
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 520;
        final horizontalPadding = narrow ? 8.0 : 16.0;
        final width = math.max(
          0.0,
          constraints.maxWidth - horizontalPadding * 2,
        );
        final axisWidth = (narrow ? 42.0 : 52.0) * scale;
        final columnWidth = (width - axisWidth) / 7;
        final rowHeight = (narrow ? 48.0 : 50.0) * scale;
        final monthLabel = '${dates.first.month}月';

        return Padding(
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          child: Column(
            children: [
              SizedBox(
                height: 48 * scale,
                child: Row(
                  children: [
                    SizedBox(
                      width: axisWidth,
                      child: Center(
                        child: Text(
                          monthLabel,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    for (var index = 0; index < 7; index++)
                      Expanded(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 3,
                            ),
                            decoration: index == activeDay
                                ? BoxDecoration(
                                    color: colorScheme.primary.withValues(
                                      alpha: .12,
                                    ),
                                    borderRadius: BorderRadius.circular(8),
                                  )
                                : null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  uiWeekdays[index].replaceFirst('星期', ''),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: index == activeDay
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: index == activeDay
                                        ? colorScheme.primary
                                        : null,
                                  ),
                                ),
                                Text(
                                  dates[index].day == 1
                                      ? '${dates[index].month}月'
                                      : '${dates[index].day}',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: index == activeDay
                                        ? colorScheme.primary
                                        : colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: const ValueKey('classroom-detail-grid-scroll'),
                  padding: const EdgeInsets.only(bottom: 16),
                  child: SevenDayTimeGrid(
                    rows: periods,
                    rowHeight: rowHeight,
                    axisWidth: axisWidth,
                    today: activeDay,
                    axis: _ClassroomAxis(
                      width: axisWidth,
                      rowHeight: rowHeight,
                      periods: periods,
                      times: times,
                      showEndTime: !narrow,
                    ),
                    children: [
                      for (final (index, block) in blocks.indexed)
                        Positioned(
                          key: ValueKey('classroom-detail-block-$index'),
                          left: axisWidth + (block.day - 1) * columnWidth,
                          top: (block.begin - 1) * rowHeight,
                          width: columnWidth,
                          height: (block.end - block.begin + 1) * rowHeight,
                          child: _ClassroomSessionCell(
                            block: block,
                            date: dates[block.day - 1],
                            location: location,
                            narrow: narrow,
                            background: colors.background(
                              CourseClass(
                                courseCode: '',
                                courseName: block.sessions.first.name,
                              ),
                              brightness,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ClassroomAxis extends StatelessWidget {
  const _ClassroomAxis({
    required this.width,
    required this.rowHeight,
    required this.periods,
    required this.times,
    required this.showEndTime,
  });

  final double width;
  final double rowHeight;
  final int periods;
  final List<SectionTime> times;
  final bool showEndTime;

  @override
  Widget build(BuildContext context) {
    final mutedColor = Theme.of(context).colorScheme.onSurfaceVariant;
    return Positioned(
      left: 0,
      top: 0,
      bottom: 0,
      width: width,
      child: RepaintBoundary(
        child: Column(
          children: [
            for (var section = 1; section <= periods; section++)
              SizedBox(
                height: rowHeight,
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        '$section',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (section <= times.length)
                        Text(
                          showEndTime
                              ? '${times[section - 1].start ?? '--:--'}\n'
                                    '${times[section - 1].end ?? '--:--'}'
                              : (times[section - 1].start ?? '--:--'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 9,
                            height: 1.2,
                            color: mutedColor,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ClassroomSessionBlock {
  _ClassroomSessionBlock(this.day, this.begin, this.end, this.sessions);

  final int day;
  final int begin;
  int end;
  final List<ClassroomCourseSession> sessions;

  int get span => end - begin + 1;
}

class _ClassroomSessionCell extends StatelessWidget {
  const _ClassroomSessionCell({
    required this.block,
    required this.date,
    required this.location,
    required this.narrow,
    required this.background,
  });

  final _ClassroomSessionBlock block;
  final DateTime date;
  final String location;
  final bool narrow;
  final Color background;

  @override
  Widget build(BuildContext context) {
    final foreground = ScheduleCourseColors.foreground(background);
    final multiple = block.sessions.length > 1;
    final label = multiple
        ? '${block.sessions.length}项安排'
        : block.sessions.first.name;
    final maxLines = block.span == 1 ? 2 : (block.span * 2).clamp(2, 6);

    return Padding(
      padding: const EdgeInsets.all(1.5),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => multiple
              ? _showSessionGroup(
                  context,
                  sessions: block.sessions,
                  date: date,
                  location: location,
                )
              : _showSessionDetail(
                  context,
                  session: block.sessions.first,
                  date: date,
                  location: location,
                ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: narrow ? 2.5 : 5,
              vertical: narrow ? 2 : 4,
            ),
            child: Center(
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: maxLines,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: narrow ? 10 : 11.5,
                  height: 1.2,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _showSessionGroup(
  BuildContext context, {
  required List<ClassroomCourseSession> sessions,
  required DateTime date,
  required String location,
}) => showUiSheet<void>(
  context,
  builder: (context) => UiSheetBody(
    title: '同一时段的排课或借用',
    subtitle: '${sessions.length}项安排',
    children: [
      for (final session in sessions)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(session.name),
          subtitle: Text(_sectionTimeSummary(session)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _showSessionDetail(
            context,
            session: session,
            date: date,
            location: location,
          ),
        ),
    ],
  ),
);

Future<void> _showSessionDetail(
  BuildContext context, {
  required ClassroomCourseSession session,
  required DateTime date,
  required String location,
}) {
  final weekdayLabel = (session.weekday >= 1 && session.weekday <= 7)
      ? uiWeekdays[session.weekday - 1]
      : '';
  final dateLabel = '${date.year}年${date.month}月${date.day}日';
  final whenDate = weekdayLabel.isEmpty
      ? dateLabel
      : '$dateLabel · $weekdayLabel';

  return showUiSheet<void>(
    context,
    builder: (context) => UiSheetBody(
      title: session.name,
      subtitle: uiNonBlank(location),
      children: [
        UiInfoRow(icon: Icons.event_outlined, text: whenDate),
        UiInfoRow(
          icon: Icons.schedule_outlined,
          text: _sectionTimeSummary(session),
        ),
      ],
    ),
  );
}

String _sectionTimeSummary(ClassroomCourseSession session) {
  final start = session.startSection;
  final count = session.sectionCount < 1 ? 1 : session.sectionCount;
  final end = start + count - 1;
  final sectionLabel = start == end ? '第$start节' : '第$start–$end节';
  final startTime = start >= 1 && start <= _classroomSectionTimes.length
      ? _classroomSectionTimes[start - 1].start
      : null;
  final endTime = end >= 1 && end <= _classroomSectionTimes.length
      ? _classroomSectionTimes[end - 1].end
      : null;
  final clockRange = uiTimeRange(startTime, endTime);
  return clockRange == null ? sectionLabel : '$sectionLabel · $clockRange';
}

List<DateTime> _resolveWeekDates(
  List<String> weekdays,
  DateTime fallbackMonday,
) {
  return [
    for (var i = 0; i < 7; i++)
      _parseIsoDate(i < weekdays.length ? weekdays[i] : null) ??
          DateTime(
            fallbackMonday.year,
            fallbackMonday.month,
            fallbackMonday.day + i,
          ),
  ];
}

final _isoDatePattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

DateTime? _parseIsoDate(String? raw) {
  if (raw == null) return null;
  final match = _isoDatePattern.firstMatch(raw.trim());
  if (match == null) return null;
  final year = int.tryParse(match[1]!);
  final month = int.tryParse(match[2]!);
  final day = int.tryParse(match[3]!);
  if (year == null || month == null || day == null) return null;
  return DateTime(year, month, day);
}

final _classroomSectionTimes = scheduleSectionTimes(courses: const []);
