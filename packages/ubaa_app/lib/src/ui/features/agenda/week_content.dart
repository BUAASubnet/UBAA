import 'package:clock/clock.dart' show clock;
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../theme.dart' show UbaaTheme, UiDisplayPreferencesScope;
import 'calendar/entry_chip.dart';
import '../../shared/layout/seven_day_grid.dart';
import 'calendar_values.dart';
import 'format.dart';
import 'list_content.dart' show agendaSourceColor;

typedef _Slot = ({
  AgendaEntry entry,
  DateTime start,
  DateTime end,
  DateTime displayEnd,
});

class AgendaWeekContent extends StatefulWidget {
  const AgendaWeekContent({
    super.key,
    required this.date,
    required this.entries,
    required this.allEntries,
    required this.onOpen,
    required this.onDate,
  });
  final DateTime date;
  final List<AgendaEntry> entries, allEntries;
  final ValueChanged<AgendaEntry> onOpen;
  final ValueChanged<DateTime> onDate;
  @override
  State<AgendaWeekContent> createState() => _AgendaWeekContentState();
}

typedef _WeekPlacement = ({
  int day,
  _Slot slot,
  int lane,
  int lanes,
  DateTime base,
});

typedef _WeekLayout = ({
  List<_WeekPlacement> placements,
  int firstHour,
  int lastHour,
  double? earliestStart,
});

class _AgendaWeekContentState extends State<AgendaWeekContent> {
  static final _asciiPattern = RegExp(r'[\x00-\x7F]');
  static const _layoutCacheLimit = 512;

  final horizontal = ScrollController();
  ScrollController? _vertical;
  int _scrollEpoch = 0;
  final List<ScrollController> _retiredVerticals = [];
  bool _retireScheduled = false;
  double _hourHeight = 56;
  bool _hasPositionedEntries = false;

  DateTime? _cachedLayoutMonday;
  List<AgendaEntry>? _cachedLayoutEntries;
  _WeekLayout? _cachedLayout;

  List<AgendaEntry>? _cachedAllEntries;
  AgendaCourseConflictIndex? _conflictIndex;
  final Map<({String text, double maxWidth, double scale, int maxLines}), int>
  _lineCountCache = {};
  final Map<({String title, double maxWidth, double scale}), String>
  _balancedTitleCache = {};

  AgendaCourseConflictIndex get _conflicts {
    final cached = _conflictIndex;
    if (cached != null && identical(_cachedAllEntries, widget.allEntries)) {
      return cached;
    }
    _cachedAllEntries = widget.allEntries;
    return _conflictIndex = AgendaCourseConflictIndex(widget.allEntries);
  }

  int _linesOf(
    String text,
    TextStyle style,
    TextScaler scaler,
    double maxWidth,
    int maxLines,
  ) {
    final key = (
      text: text,
      maxWidth: maxWidth,
      scale: scaler.scale(style.fontSize!),
      maxLines: maxLines,
    );
    final cached = _lineCountCache[key];
    if (cached != null) return cached;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: maxLines,
    )..layout(maxWidth: maxWidth);
    final lines = painter.computeLineMetrics().length;
    painter.dispose();
    if (_lineCountCache.length >= _layoutCacheLimit) {
      _lineCountCache.remove(_lineCountCache.keys.first);
    }
    return _lineCountCache[key] = lines;
  }

  String _balancedTitle(
    String rawTitle,
    TextStyle titleStyle,
    TextScaler scaler,
    double maxWidth,
  ) {
    if (rawTitle.contains(_asciiPattern)) return rawTitle;
    final key = (
      title: rawTitle,
      maxWidth: maxWidth,
      scale: scaler.scale(titleStyle.fontSize!),
    );
    final cached = _balancedTitleCache[key];
    if (cached != null) return cached;
    var result = rawTitle;
    final lines = _linesOf(rawTitle, titleStyle, scaler, maxWidth, 4);
    final per = (rawTitle.length / lines).ceil();
    if (lines > 1 && lines * per - rawTitle.length < per) {
      result = [
        for (var i = 0; i < rawTitle.length; i += per)
          rawTitle.substring(i, (i + per).clamp(0, rawTitle.length)),
      ].join('\n');
    }
    if (_balancedTitleCache.length >= _layoutCacheLimit) {
      _balancedTitleCache.remove(_balancedTitleCache.keys.first);
    }
    return _balancedTitleCache[key] = result;
  }

  static double _hours(DateTime t, DateTime base) =>
      t.difference(base).inSeconds / 3600;

  static double _initialOffsetFor(double? earliest, double hourHeight) =>
      math.max(0.0, (earliest ?? 0) - .25) * hourHeight;

  _WeekLayout _layoutWeek(DateTime monday) {
    final cached = _cachedLayout;
    if (cached != null &&
        _cachedLayoutMonday == monday &&
        identical(_cachedLayoutEntries, widget.entries)) {
      return cached;
    }
    final placements = _computePlacements(monday);
    var first = 8;
    var last = 23;
    for (final p in placements) {
      first = math.min(
        first,
        _hours(p.slot.start, p.base).floor().clamp(0, 23),
      );
      last = math.max(
        last,
        _hours(p.slot.displayEnd, p.base).ceil().clamp(1, 24),
      );
    }
    final starts = [
      for (final p in placements)
        if (p.slot.start.isAfter(p.base)) _hours(p.slot.start, p.base),
    ];
    final earliest = starts.isEmpty ? null : starts.reduce(math.min) - first;
    _cachedLayoutMonday = monday;
    _cachedLayoutEntries = widget.entries;
    return _cachedLayout = (
      placements: placements,
      firstHour: first,
      lastHour: last,
      earliestStart: earliest,
    );
  }

  void _resetVerticalController(double initialOffset) {
    if (_vertical case final previous?) {
      _retiredVerticals.add(previous);
      _scheduleRetireDispose();
      _scrollEpoch++;
    }
    _vertical = _ClampedInitialScrollController(
      initialScrollOffset: initialOffset,
    );
  }

  void _scheduleRetireDispose() {
    if (_retireScheduled || _retiredVerticals.isEmpty) return;
    _retireScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _retireScheduled = false;
      _disposeRetiredVerticals();
    });
  }

  void _disposeRetiredVerticals() {
    for (final controller in _retiredVerticals) {
      controller.dispose();
    }
    _retiredVerticals.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
    _hourHeight = 56 * scale;
    if (_vertical == null) {
      final layout = _layoutWeek(agendaWeekStart(widget.date));
      _hasPositionedEntries = layout.earliestStart != null;
      _resetVerticalController(
        _initialOffsetFor(layout.earliestStart, _hourHeight),
      );
    }
  }

  @override
  void dispose() {
    _disposeRetiredVerticals();
    horizontal.dispose();
    _vertical?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant AgendaWeekContent old) {
    super.didUpdateWidget(old);
    final monday = agendaWeekStart(widget.date);
    // 换周后网格范围会变，直接以新周最早事项上方一刻钟作为初始滚动偏移，避免首帧画 00:00 后再跳。
    if (agendaWeekStart(old.date) != monday) {
      final layout = _layoutWeek(monday);
      _hasPositionedEntries = layout.earliestStart != null;
      _resetVerticalController(
        _initialOffsetFor(layout.earliestStart, _hourHeight),
      );
    } else if (!_hasPositionedEntries &&
        !identical(old.entries, widget.entries)) {
      final layout = _layoutWeek(monday);
      if (layout.earliestStart != null) {
        _hasPositionedEntries = true;
        final untouched =
            _vertical == null ||
            !_vertical!.hasClients ||
            _vertical!.offset == 0;
        final target = _initialOffsetFor(layout.earliestStart, _hourHeight);
        if (untouched && target > 0) {
          _resetVerticalController(target);
        }
      }
    }
  }

  Widget block(AgendaEntry entry, AgendaCourseConflictIndex conflictIndex) {
    final colors = Theme.of(context).colorScheme;
    final conflict = conflictIndex.forEntry(entry).isNotEmpty;
    // 与列表视图同一来源色：浅色底加左侧色条，课程、作业一眼可分。
    final source = agendaSourceColor(entry, colors);
    final color = Color.alphaBlend(
      source.withValues(alpha: .22),
      colors.surfaceContainerLow,
    );
    final fg = colors.onSurface;
    final place = entry.local?.content.location ?? entry.school?.location;
    final titleStyle = TextStyle(
      fontSize: 10.5,
      height: 1.2,
      fontWeight: FontWeight.w500,
      color: fg,
    );
    final placeStyle = TextStyle(
      fontSize: 9.5,
      height: 1.2,
      color: fg.withValues(alpha: .85),
    );
    final adjustMidnight = UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
      context,
    );
    final rawTitle = agendaTitle(entry);
    return Padding(
      padding: const EdgeInsets.all(1),
      child: Tooltip(
        message:
            '$rawTitle · ${agendaWhen(entry, adjustMidnight: adjustMidnight)}${conflict ? ' · 与课程重叠' : ''}',
        child: Material(
          color: color,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(6),
            side: BorderSide(color: source.withValues(alpha: .35)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => widget.onOpen(entry),
            child: Container(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: source, width: 3)),
              ),
              padding: const EdgeInsets.fromLTRB(4, 3, 2, 2),
              // 按块高只排完整的行，避免末行被横向切掉一半；标题优先，地点用剩余行。
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final scaler = MediaQuery.textScalerOf(context);
                  double lineHeight(TextStyle style) =>
                      scaler.scale(style.fontSize!) * style.height!;
                  final title = _balancedTitle(
                    rawTitle,
                    titleStyle,
                    scaler,
                    constraints.maxWidth,
                  );
                  final titleLine = lineHeight(titleStyle);
                  final titleLines = (constraints.maxHeight / titleLine)
                      .floor()
                      .clamp(1, 4);
                  final usedTitle =
                      _linesOf(
                        title,
                        titleStyle,
                        scaler,
                        constraints.maxWidth,
                        titleLines,
                      ) *
                      titleLine;
                  final placeLines = place?.isNotEmpty == true
                      ? ((constraints.maxHeight - usedTitle) /
                                lineHeight(placeStyle))
                            .floor()
                            .clamp(0, 2)
                      : 0;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: titleLines,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                      if (placeLines > 0)
                        Text(
                          place!,
                          maxLines: placeLines,
                          overflow: TextOverflow.ellipsis,
                          style: placeStyle,
                        ),
                      if (conflict && constraints.maxHeight - usedTitle >= 12)
                        Icon(Icons.event_busy_outlined, size: 12, color: fg),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> blocks(
    _WeekLayout layout,
    double column,
    double axis,
    double hourHeight,
    AgendaCourseConflictIndex conflictIndex,
  ) {
    final offset = layout.firstHour * hourHeight;
    return [
      for (final p in layout.placements)
        Positioned(
          key: ValueKey('agenda-week-${agendaEntryKey(p.slot.entry)}-${p.day}'),
          left: axis + p.day * column + p.lane * column / p.lanes,
          top: math.max(0, _hours(p.slot.start, p.base) * hourHeight - offset),
          width: column / p.lanes,
          height: math.max(
            hourHeight / 2,
            _hours(p.slot.end, p.base) * hourHeight -
                math.max(_hours(p.slot.start, p.base) * hourHeight, offset),
          ),
          child: block(p.slot.entry, conflictIndex),
        ),
    ];
  }

  List<_WeekPlacement> _computePlacements(DateTime monday) {
    final placements = <_WeekPlacement>[];
    final byDay = agendaEntriesByDay(widget.entries, monday, 7);
    for (var i = 0; i < 7; i++) {
      final day = monday.add(Duration(days: i)),
          tomorrow = monday.add(Duration(days: i + 1));
      final slots = <_Slot>[];
      for (final entry in byDay[day] ?? const <AgendaEntry>[]) {
        if (entry.timing.kind != AgendaTimingKind.period) continue;
        final rawStart = agendaCachedStart(entry),
            rawEnd = agendaCachedEnd(entry);
        if (rawStart == null || rawEnd == null || !rawEnd.isAfter(rawStart))
          continue;
        final start = rawStart.isBefore(day) ? day : rawStart;
        final end = rawEnd.isAfter(tomorrow) ? tomorrow : rawEnd;
        final minimum = start.add(const Duration(minutes: 30));
        slots.add((
          entry: entry,
          start: start,
          end: end,
          displayEnd: minimum.isAfter(end) ? minimum : end,
        ));
      }
      slots.sort((a, b) => a.start.compareTo(b.start));
      slots.removeWhere(
        (signin) => slots.any(
          (course) => agendaSigninMatches(
            signin.entry,
            course.entry,
            course.start,
            course.end,
          ),
        ),
      );
      var cursor = 0;
      while (cursor < slots.length) {
        final group = <_Slot>[slots[cursor++]];
        var last = group.first.displayEnd;
        while (cursor < slots.length && slots[cursor].start.isBefore(last)) {
          final slot = slots[cursor++];
          group.add(slot);
          if (slot.displayEnd.isAfter(last)) last = slot.displayEnd;
        }
        final ends = <DateTime>[];
        final lanes = <int>[];
        for (final slot in group) {
          var lane = ends.indexWhere((end) => !end.isAfter(slot.start));
          if (lane < 0) {
            lane = ends.length;
            ends.add(slot.displayEnd);
          } else {
            ends[lane] = slot.displayEnd;
          }
          lanes.add(lane);
        }
        for (var j = 0; j < group.length; j++)
          placements.add((
            day: i,
            slot: group[j],
            lane: lanes[j],
            lanes: ends.length,
            base: day,
          ));
      }
    }
    return placements;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
      final axis = 40 * scale, hourHeight = 56 * scale;
      _hourHeight = hourHeight;
      final width = constraints.maxWidth;
      final column = (width - axis) / 7;
      final monday = agendaWeekStart(widget.date);
      final top = widget.entries
          .where(
            (e) =>
                e.timing.kind != AgendaTimingKind.period ||
                agendaCachedStart(e) == null ||
                agendaCachedEnd(e) == null,
          )
          .toList();
      final conflictIndex = _conflicts;
      final layout = _layoutWeek(monday);
      final placed = blocks(layout, column, axis, hourHeight, conflictIndex);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Scrollbar(
              controller: horizontal,
              thumbVisibility: width > constraints.maxWidth,
              notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
              child: SingleChildScrollView(
                controller: horizontal,
                scrollDirection: Axis.horizontal,
                // 七列始终放满一屏，横向滑动留给日程页切换周次。
                physics: const NeverScrollableScrollPhysics(),
                child: SizedBox(
                  width: width,
                  child: Column(
                    children: [
                      _weekHeader(monday, axis, column),
                      if (top.isNotEmpty)
                        _AllDayRow(
                          monday: monday,
                          entries: top,
                          conflictIndex: conflictIndex,
                          axis: axis,
                          column: column,
                          onOpen: widget.onOpen,
                        ),
                      _weekGridList(monday, layout, axis, hourHeight, placed),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _weekHeader(DateTime monday, double axis, double column) => Row(
    children: [
      SizedBox(width: axis),
      for (var i = 0; i < 7; i++)
        SizedBox(
          width: column,
          child: _WeekHeaderDay(
            day: monday.add(Duration(days: i)),
            index: i,
            selected: agendaDay(widget.date) == monday.add(Duration(days: i)),
            today: agendaDay(campusToday()) == monday.add(Duration(days: i)),
            onTap: () => widget.onDate(monday.add(Duration(days: i))),
          ),
        ),
    ],
  );

  Widget _weekGridList(
    DateTime monday,
    _WeekLayout layout,
    double axis,
    double hourHeight,
    List<Widget> placed,
  ) => Expanded(
    child: KeyedSubtree(
      key: ValueKey<int>(_scrollEpoch),
      child: ListView(
        controller: _vertical,
        key: const ValueKey('agenda-week-grid'),
        // 不继承状态栏等安全区内边距，网格紧贴全天行。
        padding: EdgeInsets.zero,
        children: [
          SevenDayTimeGrid(
            rows: layout.lastHour - layout.firstHour,
            rowHeight: hourHeight,
            axisWidth: axis,
            today: agendaDay(widget.date).difference(monday).inDays,
            axis: PinnedWeekAxis(
              controller: horizontal,
              width: axis,
              child: Column(
                children: [
                  for (
                    var hour = layout.firstHour;
                    hour < layout.lastHour;
                    hour++
                  )
                    SizedBox(
                      height: hourHeight,
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: Text(
                          '${hour.toString().padLeft(2, '0')}:00',
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            children: placed,
          ),
        ],
      ),
    ),
  );
}

class _ClampedInitialScrollController extends ScrollController {
  _ClampedInitialScrollController({super.initialScrollOffset});

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ClampedInitialScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _ClampedInitialScrollPosition extends ScrollPositionWithSingleContext {
  _ClampedInitialScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.oldPosition,
    super.debugLabel,
  });

  bool _clampedInitial = false;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (!_clampedInitial && hasPixels) {
      _clampedInitial = true;
      final clamped = pixels.clamp(minScrollExtent, maxScrollExtent).toDouble();
      if (clamped != pixels) {
        correctPixels(clamped);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

DateTime campusToday() => agendaDay(campusDate(clock.now()));

class _WeekHeaderDay extends StatelessWidget {
  const _WeekHeaderDay({
    required this.day,
    required this.index,
    required this.selected,
    required this.today,
    required this.onTap,
  });
  final DateTime day;
  final int index;
  final bool selected, today;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label:
          '周${['一', '二', '三', '四', '五', '六', '日'][index]} ${day.month}月${day.day}日',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                ['一', '二', '三', '四', '五', '六', '日'][index],
                style: theme.textTheme.labelSmall?.copyWith(
                  color: today ? colors.primary : colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: today
                      ? colors.primary
                      : selected
                      ? colors.primaryContainer
                      : null,
                ),
                child: Text(
                  '${day.day}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                    color: today
                        ? colors.onPrimary
                        : selected
                        ? colors.onPrimaryContainer
                        : colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 周视图表头下的全天行：全天、截止与时间待定的事项落在各自那一天的列里。
///
/// 每天最多直接显示两项，其余收成「+N」，点开看当天全部；整周没有时不显示。
class _AllDayRow extends StatelessWidget {
  const _AllDayRow({
    required this.monday,
    required this.entries,
    required this.conflictIndex,
    required this.axis,
    required this.column,
    required this.onOpen,
  });
  final DateTime monday;
  final List<AgendaEntry> entries;
  final AgendaCourseConflictIndex conflictIndex;
  final double axis, column;
  final ValueChanged<AgendaEntry> onOpen;
  static const shown = 2;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final adjustMidnight = UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
      context,
    );
    final days = List.generate(7, (_) => <AgendaEntry>[]);
    final undated = <AgendaEntry>[];
    for (final entry in entries) {
      final date = agendaEntryDate(entry, adjustMidnight: adjustMidnight);
      if (date == null) {
        undated.add(entry);
      } else {
        days[agendaDay(date).difference(monday).inDays.clamp(0, 6)].add(entry);
      }
    }
    final muted = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: axis,
            child: undated.isEmpty
                ? Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '全天',
                      textAlign: TextAlign.center,
                      style: muted,
                    ),
                  )
                : InkWell(
                    onTap: () => _showList(context, '没有日期', undated),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        '全天\n无日期 ${undated.length}',
                        textAlign: TextAlign.center,
                        style: muted,
                      ),
                    ),
                  ),
          ),
          for (var i = 0; i < 7; i++)
            SizedBox(
              width: column,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final entry in days[i].take(shown))
                    _pill(context, entry),
                  if (days[i].length > shown)
                    InkWell(
                      borderRadius: BorderRadius.circular(4),
                      onTap: () => _showList(
                        context,
                        agendaMonthDay(monday.add(Duration(days: i))),
                        days[i],
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '+${days[i].length - shown}',
                          textAlign: TextAlign.center,
                          style: muted,
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 窄列只放标题；宽列在截止事项前加时刻，时间待定的加「待定」。
  String _label(AgendaEntry entry, {required bool adjustMidnight}) {
    final title = agendaTitle(entry);
    final timing = entry.timing;
    if (timing.kind == AgendaTimingKind.period) return '待定 $title';
    if (column < 90) return title;
    if (timing.kind == AgendaTimingKind.deadline) {
      final due = agendaDisplayDue(entry, adjustMidnight: adjustMidnight);
      if (due != null) return '${agendaHm(due)} $title';
    }
    return title;
  }

  Widget _pill(BuildContext context, AgendaEntry entry) => AgendaEntryChip(
    entry: entry,
    label: _label(
      entry,
      adjustMidnight: UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
        context,
      ),
    ),
    conflict: conflictIndex.forEntry(entry).isNotEmpty,
    // 手机列宽只放得下三四个字，窄列允许两行。
    wrap: column < 90,
    onTap: () => onOpen(entry),
  );

  void _showList(BuildContext context, String title, List<AgendaEntry> items) =>
      showAgendaEntryList(
        context,
        title: title,
        entries: items,
        onOpen: onOpen,
      );
}
