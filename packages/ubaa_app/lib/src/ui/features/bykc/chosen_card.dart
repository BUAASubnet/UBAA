import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/when.dart' show uiCampusNow, uiParseCampusTime;
import 'card_parts.dart' show BykcCardFooter, BykcCardInfo, BykcCardTags;
import 'display.dart'
    show uiBykcCheckinLabel, uiBykcDate, uiBykcPassLabel, uiBykcRange;

class BykcChosenCard extends StatelessWidget {
  const BykcChosenCard({
    required this.course,
    required this.onTap,
    this.action,
    super.key,
  });

  final BykcChosenCourse course;
  final VoidCallback? onTap;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                course.courseName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
              BykcCardTags(
                category: course.subCategory?.displayName,
                selfSign: course.hasValidSignPoints,
              ),
              BykcCardInfo(
                teacher: course.courseTeacher,
                position: course.coursePosition,
                time: uiBykcRange(course.courseStartDate, course.courseEndDate),
                deadlineLabel: '退选截止',
                // 退选截止已过时不再显示。
                deadline: switch (uiParseCampusTime(
                  course.courseCancelEndDate,
                )) {
                  final end? when uiCampusNow().isBefore(end) => uiBykcDate(
                    course.courseCancelEndDate!,
                  ),
                  _ => null,
                },
              ),
              BykcCardFooter(
                action: action,
                summary: Text(
                  [
                    uiBykcCheckinLabel(course.checkin),
                    uiBykcPassLabel(course.pass),
                    if (course.score != null) '${course.score} 分',
                  ].join(' · '),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: course.pass == 1 ? theme.colorScheme.primary : null,
                    fontWeight: FontWeight.w500,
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
