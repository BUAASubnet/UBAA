import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/theme.dart';

import '../../common/detail_fields.dart' show DetailField;
import '../../common/tag.dart';
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart'
    show
        uiCampusNow,
        uiDeadlineHint,
        uiParseCampusTime,
        uiShortDateTime,
        uiShortDeadline;
import '../../write_callbacks.dart'
    show SpocSubmitFilePicker, SpocSubmitStarter;
import '../course_hub/entries.dart';
import 'assignment_files.dart' show SpocAssignmentFiles;
import 'assignment_submit.dart' show SpocSubmitBlock;
import 'spoc_files_access.dart' show SpocFilesAccess;

final _commaSplit = RegExp(r'\s*[,，]\s*');

class SpocAssignmentList extends StatelessWidget {
  const SpocAssignmentList({
    super.key,
    required this.assignments,
    this.onOpenDetail,
  });

  final List<SpocAssignmentSummary> assignments;
  final ValueChanged<String>? onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<SpocAssignmentSummary>>{};
    for (final item in assignments) {
      groups.putIfAbsent(item.courseName, () => []).add(item);
    }
    final rows = <Object>[
      for (final entry in groups.entries) ...[entry.key, ...entry.value],
    ];
    return ListView.builder(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        if (row is String) {
          final group = groups[row] ?? const <SpocAssignmentSummary>[];
          return _CourseGroupHeader(
            name: row,
            isFirst: index == 0,
            onOpenCourse: CourseHubEntries.of(context)?.spocGroup(group),
          );
        }
        final item = row as SpocAssignmentSummary;
        final canOpen =
            item.assignmentId.trim().isNotEmpty && onOpenDetail != null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: AssignmentCard.spoc(
            item,
            onTap: canOpen ? () => onOpenDetail!(item.assignmentId) : null,
          ),
        );
      },
    );
  }
}

class JudgeAssignmentList extends StatelessWidget {
  const JudgeAssignmentList({
    super.key,
    required this.assignments,
    this.onOpenDetail,
  });

  final List<JudgeAssignmentSummary> assignments;
  final void Function(String courseId, String assignmentId)? onOpenDetail;

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<JudgeAssignmentSummary>>{};
    for (final item in assignments) {
      groups.putIfAbsent(item.courseName, () => []).add(item);
    }
    final rows = <Object>[
      for (final entry in groups.entries) ...[entry.key, ...entry.value],
    ];
    return ListView.builder(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        if (row is String) {
          final group = groups[row] ?? const <JudgeAssignmentSummary>[];
          return _CourseGroupHeader(
            name: row,
            isFirst: index == 0,
            onOpenCourse: CourseHubEntries.of(context)?.judgeGroup(group),
          );
        }
        final item = row as JudgeAssignmentSummary;
        final canOpen =
            item.courseId.trim().isNotEmpty &&
            item.assignmentId.trim().isNotEmpty &&
            onOpenDetail != null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: AssignmentCard.judge(
            item,
            onTap: canOpen
                ? () => onOpenDetail!(item.courseId, item.assignmentId)
                : null,
          ),
        );
      },
    );
  }
}

class _CourseGroupHeader extends StatelessWidget {
  const _CourseGroupHeader({
    required this.name,
    required this.isFirst,
    required this.onOpenCourse,
  });

  final String name;
  final bool isFirst;
  final VoidCallback? onOpenCourse;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title = Text(
      uiNonBlank(name) ?? '课程名称未提供',
      style: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: FontWeight.w500,
        color: onOpenCourse == null
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.primary,
      ),
    );
    return Padding(
      // 组间多留一段，课程标题归属下方卡片而不是上一组。
      padding: EdgeInsets.only(top: isFirst ? 0 : 12, bottom: 8),
      child: onOpenCourse == null
          ? title
          : Align(
              alignment: Alignment.centerLeft,
              child: InkWell(
                key: ValueKey('assignment-course-${uiNonBlank(name)}'),
                borderRadius: BorderRadius.circular(8),
                onTap: onOpenCourse,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: title),
                      Icon(
                        Icons.chevron_right,
                        size: 18,
                        color: theme.colorScheme.primary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}

enum _CardSubmissionState { submitted, partial, unsubmitted, unknown }

class AssignmentCard extends StatelessWidget {
  const AssignmentCard.spoc(
    SpocAssignmentSummary assignment, {
    super.key,
    this.onTap,
    this.agendaCompleted,
  }) : _spoc = assignment,
       _judge = null;

  const AssignmentCard.judge(
    JudgeAssignmentSummary assignment, {
    super.key,
    this.onTap,
    this.agendaCompleted,
  }) : _spoc = null,
       _judge = assignment;

  AssignmentCard.hub(CourseHubAssignment assignment, {super.key, this.onTap})
    : _spoc = assignment.spoc,
      _judge = assignment.judge,
      agendaCompleted = assignment.agendaCompleted;

  final SpocAssignmentSummary? _spoc;
  final JudgeAssignmentSummary? _judge;
  final VoidCallback? onTap;
  final bool? agendaCompleted;

  @override
  Widget build(BuildContext context) {
    final String title;
    final String statusText;
    final String? due;
    final _CardSubmissionState state;
    final List<String> meta;
    if (_spoc case final spoc?) {
      title = spoc.title;
      statusText = spoc.submissionStatusText;
      due = spoc.dueTime;
      state = switch (spoc.submissionStatus) {
        SpocSubmissionStatus.submitted => _CardSubmissionState.submitted,
        SpocSubmissionStatus.unsubmitted => _CardSubmissionState.unsubmitted,
        SpocSubmissionStatus.unknown => _CardSubmissionState.unknown,
      };
      meta = [
        if (uiNonBlank(spoc.teacherName) case final t?)
          t.replaceAll(_commaSplit, '、'),
        if (uiNonBlank(spoc.score) case final s?) '分值 $s',
      ];
    } else {
      final judge = _judge!;
      title = judge.title;
      statusText = judge.submissionStatusText;
      due = judge.dueTime;
      state = switch (judge.submissionStatus) {
        JudgeSubmissionStatus.submitted => _CardSubmissionState.submitted,
        JudgeSubmissionStatus.partial => _CardSubmissionState.partial,
        JudgeSubmissionStatus.unsubmitted => _CardSubmissionState.unsubmitted,
        JudgeSubmissionStatus.unknown => _CardSubmissionState.unknown,
      };
      meta = [
        if (judge.totalProblems > 0)
          '已交 ${judge.submittedCount}/${judge.totalProblems} 题',
        // 满分为 0 的题集没有计分意义，不显示“得分 0/0”。
        if (_scored(judge.maxScore))
          if (uiNonBlank(judge.myScore) case final s?)
            '得分 $s${uiNonBlank(judge.maxScore) == null ? '' : '/${judge.maxScore}'}'
          else if (uiNonBlank(judge.maxScore) case final m?)
            '满分 $m',
      ];
    }
    final canOpen = onTap != null;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final adjustMidnight = UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
      context,
    );
    final (:label, :tone, :deadline, :now, :hint, :overdue, :dueSoon) =
        _cardStatus(state, statusText, due, adjustMidnight: adjustMidnight);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Card(
      clipBehavior: Clip.none,
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (label != null) ...[
                    const SizedBox(width: 12),
                    UiTag(label, tone: tone),
                  ],
                  // 与首页待办卡一致：可以点开的卡片末尾带箭头。
                  if (canOpen) ...[
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right,
                      size: 20,
                      color: scheme.onSurfaceVariant,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: uiNonBlank(due) == null
                          ? '截止时间未提供'
                          : '截止 ${uiShortDeadline(due!, now: now, parsed: deadline, adjustMidnight: adjustMidnight)}',
                    ),
                    if (hint != null)
                      TextSpan(
                        text: ' · $hint',
                        style: overdue || dueSoon
                            ? TextStyle(
                                color: overdue
                                    ? scheme.error
                                    : UbaaTheme.warning(scheme),
                                fontWeight: FontWeight.w500,
                              )
                            : null,
                      ),
                  ],
                ),
                style: muted,
              ),
              if (meta.isNotEmpty)
                Text(
                  meta.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
            ],
          ),
        ),
      ),
    );
  }

  ({
    String? label,
    UiTagTone tone,
    DateTime? deadline,
    DateTime now,
    String? hint,
    bool overdue,
    bool dueSoon,
  })
  _cardStatus(
    _CardSubmissionState state,
    String status,
    String? due, {
    required bool adjustMidnight,
  }) {
    final label = switch (state) {
      _CardSubmissionState.submitted =>
        agendaCompleted == false ? '本地待办' : '已提交',
      _CardSubmissionState.partial => agendaCompleted == true ? '已完成' : '部分提交',
      _CardSubmissionState.unsubmitted =>
        agendaCompleted == true ? '已完成' : '未提交',
      _CardSubmissionState.unknown =>
        agendaCompleted == true ? '已完成' : uiNonBlank(status),
    };
    final deadline = uiParseCampusTime(due);
    final now = uiCampusNow();
    final hint = deadline == null
        ? null
        : uiDeadlineHint(deadline, now: now, adjustMidnight: adjustMidnight);
    final pending =
        agendaCompleted != true &&
        (agendaCompleted == false || state != _CardSubmissionState.submitted);
    // 已过截止仍未提交用错误色；三天内到期用警示橙色。
    final overdue = deadline != null && pending && !deadline.isAfter(now);
    final dueSoon =
        deadline != null &&
        pending &&
        deadline.isAfter(now) &&
        deadline.difference(now) <= const Duration(days: 3);
    final tone = switch (state) {
      _CardSubmissionState.submitted =>
        agendaCompleted == false ? UiTagTone.warning : UiTagTone.primary,
      _CardSubmissionState.partial =>
        agendaCompleted == true ? UiTagTone.primary : UiTagTone.warning,
      _CardSubmissionState.unsubmitted =>
        agendaCompleted == true
            ? UiTagTone.primary
            : (overdue || dueSoon ? UiTagTone.error : UiTagTone.neutral),
      _CardSubmissionState.unknown =>
        agendaCompleted == true ? UiTagTone.primary : UiTagTone.neutral,
    };
    return (
      label: label,
      tone: tone,
      deadline: deadline,
      now: now,
      hint: hint,
      overdue: overdue,
      dueSoon: dueSoon,
    );
  }
}

/// 作业详情里的课程名：能对上课程中心的课程时可点，进入课程主页看课件和课堂。
class _CourseLink extends StatelessWidget {
  const _CourseLink({required this.name, required this.onOpen});

  final String? name;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = Text(
      uiNonBlank(name) ?? '课程名称未提供',
      style: theme.textTheme.bodyMedium?.copyWith(
        height: 1.5,
        color: onOpen == null
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.primary,
      ),
    );
    if (onOpen == null) return text;
    return InkWell(
      key: const ValueKey('assignment-detail-course'),
      borderRadius: BorderRadius.circular(8),
      onTap: onOpen,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: text),
          Icon(Icons.chevron_right, size: 18, color: theme.colorScheme.primary),
        ],
      ),
    );
  }
}

Widget _detailSection(
  BuildContext context,
  String title,
  List<Widget> children,
) => Padding(
  padding: const EdgeInsets.only(top: 12),
  child: Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w500,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 12),
          DefaultTextStyle.merge(
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(height: 1.6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ],
      ),
    ),
  ),
);

class SpocAssignmentDetailContent extends StatelessWidget {
  const SpocAssignmentDetailContent({
    super.key,
    required this.detail,
    this.filesAccess,
    this.onSpocSubmitWrite,
    this.pickSpocSubmitFile,
    this.canResolveWriteAction,
    this.writesEnabled = true,
  });

  final SpocAssignmentDetail detail;
  final SpocFilesAccess? filesAccess;
  final SpocSubmitStarter? onSpocSubmitWrite;
  final SpocSubmitFilePicker? pickSpocSubmitFile;

  /// 读取新鲜度与完整度是否授予提交资格；提交进行中（`writeBusy`）时仍保持
  /// `true` 以保留提交块与进度状态，仅由 [writesEnabled] 禁用按钮。
  final bool? canResolveWriteAction;
  final bool writesEnabled;

  @override
  Widget build(BuildContext context) {
    final submitAction = detail.resolveSubmitAction(
      writesEnabled: canResolveWriteAction ?? writesEnabled,
    );
    final files = SpocAssignmentFiles(
      attachment: detail.attachment,
      submittedFile: detail.submittedFile,
      access: filesAccess,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          margin: EdgeInsets.zero,
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  detail.title,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w500,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 8),
                _CourseLink(
                  name: detail.courseName,
                  onOpen: CourseHubEntries.of(
                    context,
                  )?.spocCourse(detail.courseId),
                ),
                if (uiNonBlank(detail.teacherName) case final teacher?)
                  _assignmentLine(context, '教师：$teacher'),
              ],
            ),
          ),
        ),
        _detailSection(context, '提交信息', [
          DetailField(
            label: '状态',
            value: uiNonBlank(detail.submissionStatusText) ?? '未知',
          ),
          if (uiNonBlank(detail.startTime) case final s?)
            DetailField(label: '开始时间', value: uiShortDateTime(s)),
          DetailField(
            label: '截止时间',
            value: uiNonBlank(detail.dueTime) == null
                ? '未知'
                : uiShortDeadline(
                    detail.dueTime!,
                    adjustMidnight:
                        UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
                          context,
                        ),
                  ),
          ),
          if (uiNonBlank(detail.score) case final score?)
            DetailField(label: '分值', value: score),
          if (uiNonBlank(detail.submittedAt) case final time?)
            DetailField(label: '提交时间', value: uiShortDateTime(time)),
        ]),
        if (!files.isEmpty)
          _detailSection(context, '附件与提交', files.rows(context)),
        if (submitAction != null ||
            uiNonBlank(detail.submitUnavailableReason) != null)
          _detailSection(context, '提交作业', [
            SpocSubmitBlock(
              action: submitAction,
              title: uiNonBlank(detail.title),
              reason: detail.submitUnavailableReason,
              enabled: writesEnabled,
              pickFile: pickSpocSubmitFile,
              onSubmit: onSpocSubmitWrite,
            ),
          ]),
        _detailSection(context, '作业内容', [
          SelectionArea(
            child: Text(
              uiNonBlank(detail.contentPlainText) ?? '暂无作业说明',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(height: 1.65),
            ),
          ),
        ]),
      ],
    );
  }
}

class JudgeAssignmentDetailContent extends StatelessWidget {
  const JudgeAssignmentDetailContent({
    super.key,
    required this.detail,
    required this.wide,
  });

  final JudgeAssignmentDetail detail;
  final bool wide;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Card(
        margin: EdgeInsets.zero,
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                detail.title,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontSize: 20,
                  fontWeight: FontWeight.w500,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              _CourseLink(
                name: detail.courseName,
                onOpen: CourseHubEntries.of(
                  context,
                )?.judgeCourse(detail.courseId),
              ),
            ],
          ),
        ),
      ),
      _detailSection(context, '提交信息', [
        DetailField(
          label: '状态',
          value: uiNonBlank(detail.submissionStatusText) ?? '未知',
        ),
        if (uiNonBlank(detail.startTime) case final s?)
          DetailField(label: '开始时间', value: uiShortDateTime(s)),
        DetailField(
          label: '截止时间',
          value: uiNonBlank(detail.dueTime) == null
              ? '未知'
              : uiShortDeadline(
                  detail.dueTime!,
                  adjustMidnight:
                      UiDisplayPreferencesScope.adjustMidnightDeadlineOf(
                        context,
                      ),
                ),
        ),
        if (detail.totalProblems > 0)
          DetailField(
            label: '进度',
            value: '${detail.submittedCount}/${detail.totalProblems}',
          ),
        if (uiNonBlank(detail.maxScore) case final score? when _scored(score))
          DetailField(
            label: '分数',
            value: '${uiNonBlank(detail.myScore) ?? '无'} / $score',
          ),
      ]),
      _detailSection(context, '题目明细', [
        if (detail.problems.isEmpty)
          const Text('暂无题目明细')
        else
          _JudgeProblems(problems: detail.problems, wide: wide),
      ]),
    ],
  );
}

/// 未提供满分时仍展示得分；明确为 0 时视为不计分。
bool _scored(String? maxScore) =>
    (double.tryParse(uiNonBlank(maxScore) ?? '') ?? 1) > 0;

Widget _assignmentLine(BuildContext context, String text) => Text(
  text,
  style: Theme.of(context).textTheme.bodySmall?.copyWith(
    fontSize: 13,
    height: 1.6,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
  ),
);

class _JudgeProblems extends StatelessWidget {
  const _JudgeProblems({required this.problems, required this.wide});

  final List<JudgeProblem> problems;
  final bool wide;

  @override
  Widget build(BuildContext context) => wide
      ? LayoutBuilder(
          builder: (context, constraints) => DataTable(
            dataTextStyle: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(height: 1.5),
            headingTextStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            columnSpacing: 16,
            horizontalMargin: 0,
            dataRowMinHeight: 56,
            dataRowMaxHeight: double.infinity,
            columns: const [
              DataColumn(label: Text('题目')),
              DataColumn(label: Text('状态')),
              DataColumn(label: Text('得分 / 满分')),
            ],
            rows: [
              for (final problem in problems)
                DataRow(
                  cells: [
                    DataCell(
                      SizedBox(
                        width: constraints.maxWidth * .42,
                        child: Text(problem.name),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: constraints.maxWidth * .22,
                        child: Text(problem.statusText),
                      ),
                    ),
                    DataCell(
                      SizedBox(
                        width: constraints.maxWidth * .22,
                        child: Text(
                          '${uiNonBlank(problem.score) ?? '未提供'} / ${uiNonBlank(problem.maxScore) ?? '未提供'}',
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        )
      : Column(
          children: [
            for (final (index, problem) in problems.indexed)
              Container(
                width: double.infinity,
                margin: EdgeInsets.only(top: index == 0 ? 0 : 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: UbaaTheme.insetFill(Theme.of(context).colorScheme),
                  borderRadius: BorderRadius.circular(UbaaTheme.controlRadius),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            problem.name,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w500,
                                  height: 1.5,
                                ),
                          ),
                        ),
                        if (uiNonBlank(problem.statusText)
                            case final status?) ...[
                          const SizedBox(width: 8),
                          UiTag(
                            status,
                            tone: switch (problem.status) {
                              JudgeSubmissionStatus.submitted =>
                                UiTagTone.primary,
                              JudgeSubmissionStatus.partial =>
                                UiTagTone.warning,
                              JudgeSubmissionStatus.unsubmitted ||
                              JudgeSubmissionStatus.unknown =>
                                UiTagTone.neutral,
                            },
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    _assignmentLine(
                      context,
                      '得分 ${uiNonBlank(problem.score) ?? '未提供'} / 满分 ${uiNonBlank(problem.maxScore) ?? '未提供'}',
                    ),
                  ],
                ),
              ),
          ],
        );
}
