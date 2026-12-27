import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/dialogs/sheet.dart';
import '../../shared/schedule_values.dart' show uiWeekdays;
import '../../shared/text.dart' show uiNonBlank, uiTimeRange;
import '../course_hub/entries.dart';
import 'flow.dart' show ScheduleWeekScope;

Future<void> uiShowScheduleGroup(
  BuildContext context,
  List<CourseClass> courses,
) async {
  final entries = CourseHubEntries.of(context);
  final term = ScheduleWeekScope.of(context)?.term;
  await showUiSheet<void>(
    context,
    builder: (context) => UiSheetBody(
      title: '同一时段的课程',
      subtitle: '${courses.length}门课程',
      children: [
        for (final course in courses)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(course.courseName),
            subtitle: Text(
              '第${course.beginSection}–${course.endSection}节 · ${uiNonBlank(course.placeName) ?? '地点待公布'}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () {
              final open = entries?.schedule(course.courseCode, term);
              uiShowScheduleDetails(
                context,
                course,
                onOpenCourse: open == null
                    ? null
                    : () {
                        Navigator.pop(context);
                        open();
                      },
              );
            },
          ),
      ],
    ),
  );
}

Future<void> uiShowScheduleDetails(
  BuildContext context,
  CourseClass course, {
  VoidCallback? onOpenCourse,
}) {
  final open =
      onOpenCourse ??
      CourseHubEntries.of(
        context,
      )?.schedule(course.courseCode, ScheduleWeekScope.of(context)?.term);
  // 「1周,4-6周[理论]/谭火彬[主讲]」拆成副标题里的周次和单独的教师行。
  final combined = uiNonBlank(course.weeksAndTeachers);
  final parts = combined?.split('/');
  final split =
      parts != null &&
      parts.length == 2 &&
      parts.first.contains('周') &&
      parts.every((part) => part.trim().isNotEmpty);
  final weeks = split ? parts.first.trim() : null;
  final teacher = split ? parts.last.trim() : combined;
  final place = uiNonBlank(course.placeName);
  return showUiSheet<void>(
    context,
    builder: (context) => UiSheetBody(
      title: course.courseName,
      subtitle: weeks,
      // 课程主页集中了这门课的作业、课件和课堂，作为弹层的主要操作。
      primaryAction: open == null
          ? null
          : FilledButton.tonalIcon(
              key: const ValueKey('schedule-open-course'),
              onPressed: () {
                Navigator.pop(context);
                open();
              },
              icon: const Icon(Icons.school_outlined),
              label: const Text('进入课程'),
            ),
      children: [
        // 星期、节次和时间合成一行，便于一眼看懂何时上课。
        if (_when(course) case final slot?)
          UiInfoRow(icon: Icons.schedule_outlined, text: slot),
        UiInfoRow(icon: Icons.place_outlined, text: place ?? '地点待公布'),
        if (teacher != null)
          UiInfoRow(icon: Icons.person_outline, text: teacher),
        if (uiNonBlank(course.credit) case final credit?)
          UiInfoRow(icon: Icons.school_outlined, text: '$credit 学分'),
        if (uiNonBlank(course.teachingTarget) case final target?)
          UiInfoRow(icon: Icons.groups_outlined, text: target, label: '教学对象'),
      ],
    ),
  );
}

String? _when(CourseClass course) {
  final day = course.dayOfWeek;
  final parts = [
    if (day != null && day >= 1 && day <= 7) uiWeekdays[day - 1],
    if (course.beginSection case final start?)
      course.endSection == null || course.endSection == start
          ? '第$start节'
          : '第$start–${course.endSection}节',
    ?uiTimeRange(course.beginTime, course.endTime),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}
