import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/tag.dart';
import '../../shared/when.dart' show uiCampusNow, uiDay, uiParseCampusTime;

String uiBykcStatusLabel(BykcCourseStatus status) => switch (status) {
  BykcCourseStatus.preview => '预告',
  BykcCourseStatus.available => '可选',
  BykcCourseStatus.full => '人数已满',
  BykcCourseStatus.selected => '已选',
  BykcCourseStatus.ended => '选课结束',
  BykcCourseStatus.expired => '已过期',
};

BykcCourseStatus uiBykcDisplayStatus(BykcCourse course) =>
    course.selected == true
    ? BykcCourseStatus.selected
    : bykcDisplayedFull(course)
    ? BykcCourseStatus.full
    : course.status;

String uiBykcCheckinLabel(int? value) => switch (value) {
  null => '考勤未知',
  0 => '待考勤',
  1 => '考勤通过',
  2 => '迟到',
  3 => '早退',
  4 => '缺勤',
  5 => '已上课、未下课',
  6 => '已上课(异常)、未下课',
  7 => '未上课、已下课',
  8 => '未上课、已下课(异常)',
  9 => '已上课(异常)、已下课',
  10 => '已上课、已下课(异常)',
  11 => '已上课(异常)、已下课(异常)',
  final code => '考勤状态 $code',
};

String uiBykcPassLabel(int? value) => switch (value) {
  null => '待考核',
  0 => '考核未通过',
  1 => '考核通过',
  final code => '考核状态 $code',
};

/// 列表与详情统一为“11月7日 19:00”，跨年时带年份；无法解析时原样返回。
String uiBykcDate(String value) {
  final date = DateTime.tryParse(value.trim());
  if (date == null || date.isUtc) return value.trim();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${uiDay(date)} ${two(date.hour)}:${two(date.minute)}';
}

String? uiBykcRange(String? start, String? end) {
  final begin = start?.trim(), finish = end?.trim();
  if (begin == null || begin.isEmpty) {
    return finish == null || finish.isEmpty ? null : '截至 ${uiBykcDate(finish)}';
  }
  if (finish == null || finish.isEmpty) return uiBykcDate(begin);
  final a = DateTime.tryParse(begin), b = DateTime.tryParse(finish);
  if (a != null &&
      b != null &&
      !a.isUtc &&
      !b.isUtc &&
      a.year == b.year &&
      a.month == b.month &&
      a.day == b.day) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${uiBykcDate(begin)}–${two(b.hour)}:${two(b.minute)}';
  }
  return '${uiBykcDate(begin)}–${uiBykcDate(finish)}';
}

// 沿冻结 resolveSelectTimeDisplay；只决定列表文案，不参与写入资格。
({String label, String value})? uiBykcSelectTime(BykcCourse course) {
  final start = course.courseSelectStartDate?.trim();
  final end = course.courseSelectEndDate?.trim();
  final startDate = uiParseCampusTime(start);
  if (startDate != null && uiCampusNow().isBefore(startDate)) {
    return (label: '开始选课', value: uiBykcDate(start!));
  }
  if (end != null && end.isNotEmpty) {
    return (label: '截止选课', value: uiBykcDate(end));
  }
  if (start != null && start.isNotEmpty) {
    return (label: '开始选课', value: uiBykcDate(start));
  }
  return null;
}

class BykcInfoLine extends StatelessWidget {
  const BykcInfoLine(this.label, this.value, {this.maxLines, super.key});
  final String label;
  final String? value;
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    if (value == null || value!.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            softWrap: false,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value!,
              maxLines: maxLines,
              overflow: maxLines == null ? null : TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class BykcStatusChip extends StatelessWidget {
  const BykcStatusChip(this.status, {super.key});
  final BykcCourseStatus status;

  @override
  Widget build(BuildContext context) => UiTag(
    uiBykcStatusLabel(status),
    tone:
        status == BykcCourseStatus.available ||
            status == BykcCourseStatus.selected
        ? UiTagTone.primary
        : UiTagTone.neutral,
  );
}

List<String> uiBykcCourseSearchValues(BykcCourseCatalogItem item) {
  final p = item.course;
  return [
    p.courseName,
    p.id.toString(),
    uiBykcStatusLabel(uiBykcDisplayStatus(p)),
    p.status.name,
    ...[
      p.courseTeacher,
      p.coursePosition,
      p.courseStartDate,
      p.courseEndDate,
      p.courseSelectStartDate,
      p.courseSelectEndDate,
      p.courseCancelEndDate,
      item.categoryDisplayName,
    ].whereType<String>(),
    ...item.audienceCampuses,
  ];
}

List<String> uiBykcChosenSearchValues(BykcChosenCourse p) => [
  p.courseName,
  p.courseId.toString(),
  uiBykcCheckinLabel(p.checkin),
  uiBykcPassLabel(p.pass),
  ...[
    p.courseTeacher,
    p.coursePosition,
    p.courseStartDate,
    p.courseEndDate,
    p.category?.displayName,
    p.subCategory?.displayName,
  ].whereType<String>(),
];

List<String> uiBykcStatisticSearchValues(BykcStatistic p) => [
  ...[p.categoryName, p.subCategoryName].whereType<String>(),
  p.qualified == null
      ? '未知'
      : p.qualified!
      ? '达标'
      : '未达标',
];

const uiDefaultBykcStatuses = BykcCourseFilters.defaultStatuses;

int uiBykcActiveFilterCount(BykcCourseFilters filters) =>
    (setEquals(filters.statuses, uiDefaultBykcStatuses) ? 0 : 1) +
    (filters.categories.isEmpty ? 0 : 1) +
    (filters.campuses.isEmpty ? 0 : 1) +
    (filters.hideAgendaConflicts ? 1 : 0);

bool _matchesBykcStatuses(BykcCourse course, Set<BykcCourseStatus> statuses) =>
    statuses.isEmpty ||
    statuses.any(
      (status) => switch (status) {
        BykcCourseStatus.full =>
          course.selected != true && bykcDisplayedFull(course),
        BykcCourseStatus.available =>
          course.status == BykcCourseStatus.available &&
              !bykcDisplayedFull(course),
        _ => course.status == status,
      },
    );

bool uiMatchesBykcFilters(
  BykcCourseCatalogItem item,
  Set<BykcCourseStatus> statuses,
  Set<String> categories,
  Set<String> campuses,
) =>
    _matchesBykcStatuses(item.course, statuses) &&
    (categories.isEmpty || categories.contains(item.categoryDisplayName)) &&
    (campuses.isEmpty || item.audienceCampuses.any(campuses.contains));

List<String> uiBykcCampusOptions(
  Iterable<BykcCourseCatalogItem> items,
  Set<String> selected,
) {
  final values =
      <String>{...selected, for (final item in items) ...item.audienceCampuses}
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList();
  int rank(String value) => value.startsWith('学院路')
      ? 0
      : value.startsWith('沙河')
      ? 1
      : value.startsWith('杭州')
      ? 2
      : value == '未指定校区'
      ? 3
      : 4;
  values.sort((a, b) {
    final order = rank(a).compareTo(rank(b));
    return order == 0 ? a.compareTo(b) : order;
  });
  return values;
}
