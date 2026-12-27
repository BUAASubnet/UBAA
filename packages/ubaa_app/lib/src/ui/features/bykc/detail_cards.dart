import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart' show BykcCourseWrite;
import 'detail_actions.dart';
import 'display.dart';
import 'section.dart';
import 'supplement.dart';

class BykcCourseDetailContent extends StatelessWidget {
  const BykcCourseDetailContent({
    required this.detail,
    required this.writesEnabled,
    this.pendingCourseId,
    this.onOpenChosen,
    this.onWrite,
    this.onLoadImage,
    this.onSaveImage,
    super.key,
  });

  final BykcCourseFullDetail detail;
  final bool writesEnabled;
  final int? pendingCourseId;
  final VoidCallback? onOpenChosen;
  final BykcCourseWrite? onWrite;
  final BykcCourseImageLoader? onLoadImage;
  final BykcCourseImageSaver? onSaveImage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final item = detail.course;
    final course = item.course;
    final select = course.selectAction(writesEnabled: writesEnabled);
    final deselect = course.deselectAction(writesEnabled: writesEnabled);
    final status = uiBykcDisplayStatus(course);
    final canSelect =
        writesEnabled &&
        select.eligibility == ActionEligibility.allowed &&
        select.courseId > 0;
    final canDeselect =
        writesEnabled &&
        deselect.eligibility == ActionEligibility.allowed &&
        deselect.courseId > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: theme.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  course.courseName,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 8),
                BykcStatusChip(status),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        BykcSection('基本信息', [
          BykcInfoLine('教师', course.courseTeacher),
          BykcInfoLine('地点', course.coursePosition),
          ...bykcCourseCountLines(course),
          BykcInfoLine('类别', item.categoryDisplayName),
          ...uiBykcContactFields(detail),
        ]),
        const SizedBox(height: 12),
        BykcSection('时间安排', [
          BykcInfoLine(
            '上课',
            uiBykcRange(course.courseStartDate, course.courseEndDate),
          ),
          BykcInfoLine(
            '选课',
            uiBykcRange(
              course.courseSelectStartDate,
              course.courseSelectEndDate,
            ),
          ),
          BykcInfoLine(
            '退选截止',
            course.courseCancelEndDate == null
                ? null
                : uiBykcDate(course.courseCancelEndDate!),
          ),
        ]),
        ...uiBykcSupplementSections(
          detail,
          onLoadImage: onLoadImage,
          onSaveImage: onSaveImage,
        ),
        if (detail.signConfig != null || detail.attendance != null) ...[
          const SizedBox(height: 12),
          BykcSection('上课信息', [
            if (detail.attendance != null)
              BykcInfoLine(
                '考勤',
                uiBykcCheckinLabel(detail.attendance?.checkin),
              ),
            if (detail.attendance != null)
              BykcInfoLine(
                '考核',
                detail.attendance?.pass == null
                    ? '考核未知'
                    : uiBykcPassLabel(detail.attendance!.pass),
              ),
            if (detail.signConfig != null)
              ...uiBykcDisplaySignFields(detail.signConfig),
          ]),
        ],
        if ((course.selected == true && onOpenChosen != null) ||
            onWrite != null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (onWrite != null && (course.selected != true || canSelect))
                FilledButton.tonalIcon(
                  onPressed: canSelect
                      ? () => onWrite!(select.operation, select.courseId)
                      : null,
                  icon: bykcWriteIcon(
                    select.operation,
                    select.courseId,
                    pendingCourseId: pendingCourseId,
                  ),
                  label: Text(
                    bykcWriteLabel(
                      select.operation,
                      select.courseId,
                      pendingCourseId: pendingCourseId,
                    ),
                  ),
                ),
              if (onWrite != null && (course.selected != false || canDeselect))
                OutlinedButton.icon(
                  onPressed: canDeselect
                      ? () => onWrite!(deselect.operation, deselect.courseId)
                      : null,
                  icon: bykcWriteIcon(
                    deselect.operation,
                    deselect.courseId,
                    pendingCourseId: pendingCourseId,
                  ),
                  label: Text(
                    bykcWriteLabel(
                      deselect.operation,
                      deselect.courseId,
                      pendingCourseId: pendingCourseId,
                    ),
                  ),
                ),
              if (course.selected == true && onOpenChosen != null)
                OutlinedButton.icon(
                  onPressed: !writesEnabled ? null : onOpenChosen,
                  icon: const Icon(Icons.fact_check_outlined),
                  label: const Text('查看上课与下课'),
                ),
            ],
          ),
          if (onWrite != null &&
              !canSelect &&
              !canDeselect &&
              status == BykcCourseStatus.full)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('该课程人数已满，当前不可选择。'),
            ),
        ],
      ],
    );
  }
}

class BykcChosenDetailContent extends StatelessWidget {
  const BykcChosenDetailContent({
    required this.course,
    required this.writesEnabled,
    this.fullDetail,
    this.pendingCourseId,
    this.onWrite,
    this.onSign,
    this.onLoadImage,
    this.onSaveImage,
    super.key,
  });

  final BykcChosenCourse course;
  final BykcCourseFullDetail? fullDetail;
  final bool writesEnabled;
  final int? pendingCourseId;
  final BykcCourseWrite? onWrite;
  final BykcSignStarter? onSign;
  final BykcCourseImageLoader? onLoadImage;
  final BykcCourseImageSaver? onSaveImage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final deselect = course.deselectAction(writesEnabled: writesEnabled);
    final signActions = course.signActions(writesEnabled: writesEnabled);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          color: theme.colorScheme.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              course.courseName,
              style: theme.textTheme.headlineSmall?.copyWith(
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        BykcSection('基本信息', [
          BykcInfoLine('教师', course.courseTeacher),
          BykcInfoLine('地点', course.coursePosition),
          BykcInfoLine(
            '分类',
            [
              course.category?.displayName,
              course.subCategory?.displayName,
            ].whereType<String>().join(' / '),
          ),
          ...uiBykcContactFields(fullDetail),
        ]),
        const SizedBox(height: 12),
        BykcSection('时间安排', [
          BykcInfoLine(
            '上课',
            uiBykcRange(course.courseStartDate, course.courseEndDate),
          ),
          BykcInfoLine(
            '选课时间',
            course.selectDate == null ? null : uiBykcDate(course.selectDate!),
          ),
          BykcInfoLine(
            '退选截止',
            course.courseCancelEndDate == null
                ? null
                : uiBykcDate(course.courseCancelEndDate!),
          ),
        ]),
        if (fullDetail case final detail?)
          ...uiBykcSupplementSections(
            detail,
            onLoadImage: onLoadImage,
            onSaveImage: onSaveImage,
          ),
        const SizedBox(height: 12),
        BykcSection('上课信息', [
          BykcInfoLine('考勤', uiBykcCheckinLabel(course.checkin)),
          BykcInfoLine('考核', uiBykcPassLabel(course.pass)),
          BykcInfoLine('成绩', course.score == null ? null : '${course.score} 分'),
          ...uiBykcDisplaySignFields(
            fullDetail?.signConfig ?? course.signConfig,
          ),
        ]),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final action in signActions)
              bykcSignButton(
                action,
                writesEnabled: writesEnabled,
                onSign: onSign,
              ),
            if (onWrite != null)
              OutlinedButton.icon(
                onPressed:
                    writesEnabled &&
                        deselect.eligibility == ActionEligibility.allowed &&
                        deselect.courseId > 0
                    ? () => onWrite!(deselect.operation, deselect.courseId)
                    : null,
                icon: bykcWriteIcon(
                  deselect.operation,
                  deselect.courseId,
                  pendingCourseId: pendingCourseId,
                ),
                label: Text(
                  bykcWriteLabel(
                    deselect.operation,
                    deselect.courseId,
                    pendingCourseId: pendingCourseId,
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
