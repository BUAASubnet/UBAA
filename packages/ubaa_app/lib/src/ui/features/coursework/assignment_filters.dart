import 'package:clock/clock.dart' show clock;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/filters/filter_section.dart';

/// 展示条件独立于网络查询，父列表保留条件直到页面销毁。
class AssignmentListFilters {
  const AssignmentListFilters({
    this.isSpoc = false,
    this.byStart = false,
    this.ascending = true,
    this.showExpired = false,
    this.onlyUnfinished = true,
  });

  final bool isSpoc, byStart, ascending, showExpired, onlyUnfinished;

  int get activeCount =>
      (byStart ? 1 : 0) +
      (ascending ? 0 : 1) +
      (showExpired ? 1 : 0) +
      (onlyUnfinished ? 0 : 1);

  AssignmentListFilters copyWith({
    bool? byStart,
    bool? ascending,
    bool? showExpired,
    bool? onlyUnfinished,
  }) {
    final expired = showExpired ?? this.showExpired;
    return AssignmentListFilters(
      isSpoc: isSpoc,
      byStart: byStart ?? this.byStart,
      ascending: ascending ?? this.ascending,
      showExpired: expired,
      onlyUnfinished:
          (isSpoc || !expired) && (onlyUnfinished ?? this.onlyUnfinished),
    );
  }

  List<SpocAssignmentSummary> applySpoc(
    List<SpocAssignmentSummary> source,
    String search, {
    DateTime? now,
  }) => _apply<SpocAssignmentSummary>(
    source,
    search,
    now: now,
    titleOf: (item) => item.title,
    courseOf: (item) => item.courseName,
    startOf: (item) => item.startTime,
    dueOf: (item) => item.dueTime,
    isUnfinished: (item) =>
        item.submissionStatus == SpocSubmissionStatus.unsubmitted,
  );

  List<JudgeAssignmentSummary> applyJudge(
    List<JudgeAssignmentSummary> source,
    String search, {
    DateTime? now,
  }) => _apply<JudgeAssignmentSummary>(
    source,
    search,
    now: now,
    titleOf: (item) => item.title,
    courseOf: (item) => item.courseName,
    startOf: (item) => item.startTime,
    dueOf: (item) => item.dueTime,
    isUnfinished: (item) =>
        item.submissionStatus == JudgeSubmissionStatus.unsubmitted ||
        item.submissionStatus == JudgeSubmissionStatus.partial,
  );

  List<T> _apply<T>(
    List<T> source,
    String search, {
    DateTime? now,
    required String Function(T) titleOf,
    required String Function(T) courseOf,
    required String? Function(T) startOf,
    required String? Function(T) dueOf,
    required bool Function(T) isUnfinished,
  }) {
    final query = search.trim().toLowerCase();
    final time = now ?? clock.now();
    final result = <({T item, String title, String course, DateTime? date})>[];
    for (final item in source) {
      final title = titleOf(item);
      final course = courseOf(item);
      if (query.isNotEmpty &&
          !title.toLowerCase().contains(query) &&
          !course.toLowerCase().contains(query)) {
        continue;
      }
      if (onlyUnfinished && !isUnfinished(item)) continue;
      final due = _date(dueOf(item));
      if (!showExpired && due != null && due.isBefore(time)) continue;
      // 日期只解析一次，排序比较复用结果。
      result.add((
        item: item,
        title: title,
        course: course,
        date: byStart ? _date(startOf(item)) : due,
      ));
    }
    result.sort((left, right) {
      final at = left.date;
      final bt = right.date;
      var order = at == null
          ? (bt == null ? 0 : 1)
          : (bt == null ? -1 : at.compareTo(bt));
      if (order == 0) order = left.course.compareTo(right.course);
      if (order == 0) order = left.title.compareTo(right.title);
      return ascending ? order : -order;
    });
    return [for (final entry in result) entry.item];
  }

  static final _datePattern = RegExp(
    r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?$',
  );

  static DateTime? _date(String? value) {
    final normalized = value?.trim().replaceAll(' ', 'T');
    if (normalized == null || !_datePattern.hasMatch(normalized)) return null;
    final date = DateTime.tryParse(normalized);
    // DateTime 会归一化不存在的日期；旧版将此类值视为未知。
    if (date == null ||
        date.toIso8601String().substring(0, 16) !=
            normalized.substring(0, 16)) {
      return null;
    }
    return date;
  }
}

class AssignmentFilterControls extends StatelessWidget {
  const AssignmentFilterControls({
    super.key,
    required this.filters,
    required this.onChanged,
    this.onLoadHistory,
  });

  final AssignmentListFilters filters;
  final ValueChanged<AssignmentListFilters> onChanged;
  final VoidCallback? onLoadHistory;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      UiFilterSection(
        title: '排序方式',
        chips: [
          for (final (start, label) in [(false, '按截止时间'), (true, '按开始时间')])
            ChoiceChip(
              label: Text(label),
              selected: filters.byStart == start,
              onSelected: (_) => onChanged(filters.copyWith(byStart: start)),
            ),
        ],
      ),
      UiFilterSection(
        title: '顺序',
        chips: [
          for (final (ascending, label) in [(true, '升序'), (false, '降序')])
            ChoiceChip(
              label: Text(label),
              selected: filters.ascending == ascending,
              onSelected: (_) =>
                  onChanged(filters.copyWith(ascending: ascending)),
            ),
        ],
      ),
      UiFilterSection(
        title: '范围',
        chips: [
          FilterChip(
            label: Text(filters.isSpoc ? '仅显示未提交' : '仅显示未完成'),
            selected: filters.onlyUnfinished,
            onSelected: !filters.isSpoc && filters.showExpired
                ? null
                : (value) => onChanged(filters.copyWith(onlyUnfinished: value)),
          ),
          FilterChip(
            label: const Text('显示已截止'),
            selected: filters.showExpired,
            onSelected: (value) =>
                onChanged(filters.copyWith(showExpired: value)),
          ),
        ],
      ),
      if (filters.showExpired && onLoadHistory != null) ...[
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: onLoadHistory,
          icon: const Icon(Icons.history),
          label: const Text('加载历史作业'),
        ),
      ],
    ],
  );
}
