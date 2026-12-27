import 'dart:math' as math;
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/section.dart' show UiSectionTitle;
import '../../shared/layout/seven_day_grid.dart';
import '../../shared/schedule_values.dart' show uiScheduled, uiWeekdays;
import '../../shared/text.dart' show uiNonBlank;
import '../../theme.dart' show UbaaTheme;
import 'colors.dart' show ScheduleCourseColors;
import 'detail.dart' show uiShowScheduleDetails, uiShowScheduleGroup;
import 'flow.dart' show ScheduleWeekScope;

/// 冻结旧版的七日节次网格；时间缺失或冲突不造成课程丢失。
class ScheduleContent extends StatefulWidget {
  const ScheduleContent({
    super.key,
    required this.courses,
    this.sectionTimes,
    this.scheduleCode,
    this.timeSource,
    this.emptyMessage = '本周暂无课程',
  });

  factory ScheduleContent.fromSchedule(
    WeeklySchedule schedule, {
    Key? key,
    String emptyMessage = '本周暂无课程',
  }) => ScheduleContent(
    key: key,
    courses: schedule.arrangedList,
    sectionTimes: schedule.sectionTimes,
    scheduleCode: schedule.code,
    emptyMessage: emptyMessage,
  );

  final List<CourseClass> courses;
  final List<SectionTime>? sectionTimes;
  final String? scheduleCode;
  final List<CourseClass>? timeSource;
  final String emptyMessage;

  @override
  State<ScheduleContent> createState() => _ScheduleContentState();
}

class _ScheduleContentState extends State<ScheduleContent> {
  final _colors = ScheduleCourseColors();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
      final dates = ScheduleWeekScope.of(context)?.headerDateLabels;
      final colors = ScheduleWeekScope.colorsOf(context) ?? _colors;
      colors.register(widget.timeSource ?? widget.courses);
      final gutter = UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width);
      // 七列始终占满屏宽：左右滑动留给切换周次，不做横向滚动。
      final width = constraints.maxWidth - gutter * 2;
      final periodHeight = 64 * scale;
      final times = scheduleSectionTimes(
        explicit: widget.sectionTimes ?? const [],
        courses: widget.timeSource ?? widget.courses,
        code: widget.scheduleCode,
      );
      // 给五字符时间留足宽度，避免两行时间再次自动折行。
      final axisWidth = 52 * scale;
      final groups = <_ScheduleBlock>[];
      (int, int)? overlap;
      final unknown = <CourseClass>[];
      var periods = math.max(14, times.length);
      for (final course in widget.courses) {
        if (!uiScheduled(course)) {
          unknown.add(course);
          continue;
        }
        periods = math.max(periods, course.endSection!);
      }
      // 同一天相交的时间段合并为可打开的课程组，避免后画课程遮掉前者。
      for (var day = 1; day <= 7; day++) {
        final dayCourses =
            widget.courses
                .where((c) => uiScheduled(c) && c.dayOfWeek == day)
                .toList()
              ..sort((a, b) => a.beginSection!.compareTo(b.beginSection!));
        for (final course in dayCourses) {
          if (groups.isNotEmpty &&
              groups.last.day == day &&
              course.beginSection! <= groups.last.end) {
            overlap ??= (day, course.beginSection!);
            groups.last.end = math.max(groups.last.end, course.endSection!);
            groups.last.courses.add(course);
          } else {
            groups.add(
              _ScheduleBlock(day, course.beginSection!, course.endSection!, [
                course,
              ]),
            );
          }
        }
      }
      // 始终显示整周七天，切换周次时列宽和日期位置保持不变。
      const dayCount = 7;
      final columnWidth = (width - axisWidth) / dayCount;
      final now = homeCampusTime(clock.now());
      final todayIndex = dates?.indexOf('${now.month}-${now.day}') ?? -1;
      final today = todayIndex >= 0 && todayIndex < dayCount
          ? todayIndex
          : null;
      final nowOffset = today == null
          ? null
          : _nowOffset(now, times, periodHeight);
      final accent = Theme.of(context).colorScheme.primary;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        child: SizedBox(
          width: width,
          height: constraints.maxHeight,
          child: Column(
            children: [
              SizedBox(
                height: 56 * scale,
                child: Row(
                  children: [
                    // 七列放不下“11月2日”：月份放在左上角，列内只写“2日”。
                    SizedBox(
                      width: axisWidth,
                      child: Center(
                        child: Text(
                          _scheduleHeaderMonth(dates) ?? '',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                    for (var index = 0; index < dayCount; index++)
                      Expanded(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 2,
                              vertical: 2,
                            ),
                            decoration: index == today
                                ? BoxDecoration(
                                    color: accent.withValues(alpha: .12),
                                    borderRadius: BorderRadius.circular(8),
                                  )
                                : null,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _weekday(index + 1),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: index == today
                                        ? FontWeight.w500
                                        : FontWeight.w400,
                                    color: index == today ? accent : null,
                                  ),
                                ),
                                if (dates?[index] case final date?)
                                  Text(
                                    _scheduleHeaderDay(date),
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: index == today
                                          ? accent
                                          : Theme.of(
                                              context,
                                            ).colorScheme.onSurfaceVariant,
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
                child: ListView(
                  key: const ValueKey('schedule-grid-scroll'),
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    if (widget.courses.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Center(child: Text(widget.emptyMessage)),
                      ),
                    SevenDayTimeGrid(
                      rows: periods,
                      rowHeight: periodHeight,
                      axisWidth: axisWidth,
                      today: today,
                      axis: _ScheduleAxis(
                        width: axisWidth,
                        rowHeight: periodHeight,
                        periods: periods,
                        times: times,
                      ),
                      children: [
                        for (final (index, group) in groups.indexed)
                          Positioned(
                            key: ValueKey('schedule-block-$index'),
                            left: axisWidth + (group.day - 1) * columnWidth,
                            top: (group.begin - 1) * periodHeight,
                            width: columnWidth,
                            height:
                                (group.end - group.begin + 1) * periodHeight,
                            child: _ScheduleCell(
                              group: group,
                              background: colors.background(
                                group.courses.first,
                                Theme.of(context).brightness,
                              ),
                            ),
                          ),
                        if (today != null && nowOffset != null)
                          Positioned(
                            key: const ValueKey('schedule-now-line'),
                            left: axisWidth + today * columnWidth - 4,
                            top: nowOffset - 4,
                            width: columnWidth + 4,
                            height: 8,
                            child: IgnorePointer(
                              child: Row(
                                children: [
                                  Container(
                                    width: 8,
                                    height: 8,
                                    decoration: BoxDecoration(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  Expanded(
                                    child: Container(
                                      height: 2,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.error,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (unknown.isNotEmpty)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          width: constraints.maxWidth - gutter * 2,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const UiSectionTitle('时间待定'),
                              for (final (i, course) in unknown.indexed) ...[
                                if (i > 0) const SizedBox(height: 8),
                                Card(
                                  child: ListTile(
                                    title: Text(course.courseName),
                                    subtitle: Text(
                                      uiNonBlank(course.placeName) ?? '地点待公布',
                                    ),
                                    trailing: const Icon(Icons.chevron_right),
                                    onTap: () =>
                                        uiShowScheduleDetails(context, course),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

class _ScheduleAxis extends StatelessWidget {
  const _ScheduleAxis({
    required this.width,
    required this.rowHeight,
    required this.periods,
    required this.times,
  });
  final List<SectionTime> times;
  final double width, rowHeight;
  final int periods;
  @override
  Widget build(BuildContext context) => Positioned(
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
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    // 时间段：开始与结束上下排列。
                    Text(
                      section <= times.length
                          ? '${times[section - 1].start ?? '--:--'}\n'
                                '${times[section - 1].end ?? '--:--'}'
                          : '--:--',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10,
                        height: 1.3,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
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

String _weekday(int day) => uiWeekdays[day - 1].replaceFirst('星期', '周');

class _ScheduleBlock {
  _ScheduleBlock(this.day, this.begin, this.end, this.courses);
  final int day, begin;
  int end;
  final List<CourseClass> courses;
}

class _ScheduleCell extends StatelessWidget {
  const _ScheduleCell({required this.group, required this.background});
  final Color background;
  final _ScheduleBlock group;
  @override
  Widget build(BuildContext context) {
    final course = group.courses.first;
    final foreground = ScheduleCourseColors.foreground(background);
    final multiple = group.courses.length > 1;
    final short = group.end == group.begin;
    return Padding(
      padding: const EdgeInsets.all(1),
      child: Material(
        color: background,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: () => multiple
              ? uiShowScheduleGroup(context, group.courses)
              : uiShowScheduleDetails(context, course),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    multiple ? '${group.courses.length}门课程' : course.courseName,
                    textAlign: TextAlign.center,
                    maxLines: short ? 2 : 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 14 / 12,
                      fontWeight: FontWeight.w500,
                      color: foreground,
                    ),
                  ),
                ),
                if (!short && multiple)
                  Text(
                    '点击查看',
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: foreground),
                  ),
                if (!multiple && uiNonBlank(course.placeName) != null)
                  Flexible(
                    child: Text(
                      course.placeName!,
                      textAlign: TextAlign.center,
                      maxLines: short ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        height: 12 / 10,
                        color: foreground.withValues(alpha: .8),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final _scheduleHmPattern = RegExp(r'^(\d{1,2}):(\d{2})');
final _scheduleMonthDayPattern = RegExp(r'^(\d{1,2})-(\d{1,2})$');

/// 当前时刻在节次网格中的纵向位置；不在任何节次或课间范围内时不画。
double? _nowOffset(DateTime now, List<SectionTime> times, double rowHeight) {
  int? minutes(String? value) {
    final match = _scheduleHmPattern.firstMatch(value ?? '');
    if (match == null) return null;
    return int.parse(match[1]!) * 60 + int.parse(match[2]!);
  }

  final current = now.hour * 60 + now.minute;
  for (var i = 0; i < times.length; i++) {
    final start = minutes(times[i].start), end = minutes(times[i].end);
    if (start == null || end == null) continue;
    if (current < start) return i == 0 ? null : i * rowHeight;
    if (current <= end) {
      return (i + (current - start) / math.max(1, end - start)) * rowHeight;
    }
  }
  return null;
}

/// 表头日期来自“月-日”；解析失败时原样显示。
(int, int)? _monthDay(String? label) {
  final match = _scheduleMonthDayPattern.firstMatch(label ?? '');
  return match == null ? null : (int.parse(match[1]!), int.parse(match[2]!));
}

String? _scheduleHeaderMonth(List<String?>? dates) =>
    switch (_monthDay(dates?.firstOrNull)) {
      (final month, _) => '$month月',
      null => null,
    };

/// 每月 1 日改写月份，跨月的一周也能看出换月。
String _scheduleHeaderDay(String label) => switch (_monthDay(label)) {
  (final month, 1) => '$month月',
  (_, final day) => '$day日',
  null => label,
};
