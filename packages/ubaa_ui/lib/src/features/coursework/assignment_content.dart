import 'package:ubaa_ui/src/theme.dart';
import 'dart:async';
import '../assistant/suggestions.dart';
import '../course_hub/course_format.dart'
    show CourseHubBucket, courseHubBucket, courseHubDue;
import '../course_hub/entries.dart';
import 'package:flutter/material.dart';
import '../../common/detail_fields.dart' show DetailField;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../shared/text.dart' show uiNonBlank;
import '../../shared/when.dart'
    show uiCampusNow, uiDeadlineHint, uiParseCampusTime, uiShortDateTime;
import '../../common/tag.dart';
import 'assignment_files.dart' show SpocAssignmentFiles;
import 'assignment_submit.dart' show SpocSubmitBlock;
import '../../write_callbacks.dart'
    show SpocSubmitFilePicker, SpocSubmitStarter;
import 'spoc_files_access.dart' show SpocFilesAccess;

final _commaSplit = RegExp(r'\s*[,，]\s*');

bool uiSupportsAssignmentContent(
  FeatureId feature,
  List<FeatureDetail> details,
) => details.every(
  (detail) => switch (feature) {
    FeatureId.spoc => detail.presentation is SpocAssignmentPresentation,
    FeatureId.judge => detail.presentation is JudgeAssignmentPresentation,
    _ => false,
  },
);

List<String> uiAssignmentSearchValues(FeaturePresentation? presentation) =>
    switch (presentation) {
      SpocAssignmentPresentation p => [
        p.courseName,
        p.courseId,
        p.assignmentId,
        p.statusText,
        p.contentPlainText ?? '',
      ],
      JudgeAssignmentPresentation p => [
        p.courseName,
        p.courseId,
        p.assignmentId,
        p.statusText,
        p.contentPlainText ?? '',
        for (final problem in p.problems) ...[
          problem.name,
          problem.statusText,
          problem.score ?? '',
          problem.maxScore ?? '',
        ],
      ],
      _ => [],
    };

class AssignmentContent extends StatelessWidget {
  const AssignmentContent({
    required this.details,
    this.onNavigate,
    this.filesAccess,
    this.onSpocSubmitWrite,
    this.pickSpocSubmitFile,
    this.writesEnabled = true,
  });
  final List<FeatureDetail> details;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final SpocFilesAccess? filesAccess;
  final SpocSubmitStarter? onSpocSubmitWrite;
  final SpocSubmitFilePicker? pickSpocSubmitFile;
  final bool writesEnabled;

  Widget? _detailSuggestion(BuildContext context) {
    if (AssistantSuggestions.of(context) == null ||
        courseHubBucket(details.single, uiCampusNow()) !=
            CourseHubBucket.pending) {
      return null;
    }
    return assignmentSuggestion(context, 1, courseHubDue(details.single));
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final summary = details.every(
        (detail) => switch (detail.presentation) {
          SpocAssignmentPresentation p => !p.isDetail,
          JudgeAssignmentPresentation p => !p.isDetail,
          _ => false,
        },
      );
      final groups = <String, List<FeatureDetail>>{};
      if (summary) {
        for (final detail in details) {
          final key = switch (detail.presentation) {
            SpocAssignmentPresentation p => p.courseName,
            JudgeAssignmentPresentation p => p.courseName,
            _ => '',
          };
          groups.putIfAbsent(key, () => []).add(detail);
        }
      } else {
        // 批量详情保持调用者顺序，不按课程重新排列。
        groups[''] = details;
      }
      final rows = <Object>[
        if (!summary && details.length == 1) ?_detailSuggestion(context),
        for (final entry in groups.entries) ...[
          if (summary) entry.key,
          ...entry.value,
        ],
      ];
      return ListView.builder(
        // 顶部与其他页面一致，紧贴页面标题。
        padding: UbaaTheme.pageInsets(context, top: 8),
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final row = rows[index];
          if (row is Widget) return row;
          if (row is String) {
            final group = groups[row] ?? const <FeatureDetail>[];
            // 课件、课堂已移到课程主页；能对上课程时，整行标题可点进入课程。
            final open = CourseHubEntries.of(context)?.group(group);
            final theme = Theme.of(context);
            final title = Text(
              uiNonBlank(row) ?? '课程名称未提供',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
                color: open == null
                    ? theme.colorScheme.onSurfaceVariant
                    : theme.colorScheme.primary,
              ),
            );
            return Padding(
              // 组间多留一段，课程标题归属下方卡片而不是上一组。
              padding: EdgeInsets.only(top: index == 0 ? 0 : 12, bottom: 8),
              child: open == null
                  ? title
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: InkWell(
                        key: ValueKey('assignment-course-${uiNonBlank(row)}'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: open,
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
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: AssignmentCard(
              detail: row as FeatureDetail,
              wide: constraints.maxWidth >= 740,
              onNavigate: onNavigate,
              filesAccess: filesAccess,
              onSpocSubmitWrite: onSpocSubmitWrite,
              pickSpocSubmitFile: pickSpocSubmitFile,
              writesEnabled: writesEnabled,
            ),
          );
        },
      );
    },
  );
}

/// 作业详情里的课程名：能对上课程中心的课程时可点，进入课程主页看课件和课堂。
class _CourseLink extends StatelessWidget {
  const _CourseLink({required this.detail, required this.name});
  final FeatureDetail detail;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final open = CourseHubEntries.of(context)?.group([detail]);
    final text = Text(
      uiNonBlank(name) ?? '课程名称未提供',
      style: theme.textTheme.bodyMedium?.copyWith(
        height: 1.5,
        color: open == null
            ? theme.colorScheme.onSurfaceVariant
            : theme.colorScheme.primary,
      ),
    );
    if (open == null) return text;
    return InkWell(
      key: const ValueKey('assignment-detail-course'),
      borderRadius: BorderRadius.circular(8),
      onTap: open,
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

class AssignmentCard extends StatelessWidget {
  const AssignmentCard({
    required this.detail,
    required this.wide,
    this.onNavigate,
    this.filesAccess,
    this.onSpocSubmitWrite,
    this.pickSpocSubmitFile,
    this.writesEnabled = true,
    this.agendaCompleted,
  });
  final FeatureDetail detail;
  final bool wide;
  final SpocFilesAccess? filesAccess;
  final SpocSubmitStarter? onSpocSubmitWrite;
  final SpocSubmitFilePicker? pickSpocSubmitFile;
  final bool writesEnabled;
  final bool? agendaCompleted;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;

  @override
  Widget build(BuildContext context) {
    final p = detail.presentation;
    final (status, due, state, summary) = switch (p) {
      SpocAssignmentPresentation p => (
        p.statusText,
        p.dueTime,
        p.status,
        !p.isDetail,
      ),
      JudgeAssignmentPresentation p => (
        p.statusText,
        p.dueTime,
        p.status,
        !p.isDetail,
      ),
      // structure: open-set 作业卡片只消费 SPOC 与希冀作业表现类型
      _ => ('', null, AssignmentSubmissionStatus.unknown, false),
    };
    if (!summary) {
      return _AssignmentDetail(
        detail: detail,
        wide: wide,
        filesAccess: filesAccess,
        onSpocSubmitWrite: onSpocSubmitWrite,
        pickSpocSubmitFile: pickSpocSubmitFile,
        writesEnabled: writesEnabled,
      );
    }
    final target = detail.readNavigation;
    final canOpen = target != null && onNavigate != null;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (:label, :tone, :deadline, :now, :hint, :overdue, :dueSoon) =
        _cardStatus(state, status, due);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final meta = _cardMeta(p);
    return Card.outlined(
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.none,
      child: InkWell(
        borderRadius: BorderRadius.circular(UbaaTheme.cardRadius),
        onTap: canOpen ? () => onNavigate!(target) : null,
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
                      detail.title,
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
                          : '截止 ${uiShortDateTime(due!, now: now, parsed: deadline)}',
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
  _cardStatus(AssignmentSubmissionStatus state, String status, String? due) {
    final label = switch (state) {
      AssignmentSubmissionStatus.submitted =>
        agendaCompleted == false ? '本地待办' : '已提交',
      AssignmentSubmissionStatus.partial =>
        agendaCompleted == true ? '已完成' : '部分提交',
      AssignmentSubmissionStatus.unsubmitted =>
        agendaCompleted == true ? '已完成' : '未提交',
      AssignmentSubmissionStatus.unknown =>
        agendaCompleted == true ? '已完成' : uiNonBlank(status),
    };
    final deadline = uiParseCampusTime(due);
    final now = uiCampusNow();
    final hint = deadline == null ? null : uiDeadlineHint(deadline, now: now);
    final pending =
        agendaCompleted != true &&
        (agendaCompleted == false ||
            state != AssignmentSubmissionStatus.submitted);
    // 已过截止仍未提交用错误色；三天内到期用警示橙色。
    final overdue = deadline != null && pending && !deadline.isAfter(now);
    final dueSoon =
        deadline != null &&
        pending &&
        deadline.isAfter(now) &&
        deadline.difference(now) <= const Duration(days: 3);
    final tone = switch (state) {
      AssignmentSubmissionStatus.submitted =>
        agendaCompleted == false ? UiTagTone.warning : UiTagTone.primary,
      AssignmentSubmissionStatus.partial =>
        agendaCompleted == true ? UiTagTone.primary : UiTagTone.warning,
      AssignmentSubmissionStatus.unsubmitted =>
        agendaCompleted == true
            ? UiTagTone.primary
            : (overdue || dueSoon ? UiTagTone.error : UiTagTone.neutral),
      AssignmentSubmissionStatus.unknown =>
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

List<String> _cardMeta(FeaturePresentation? p) {
  return p is SpocAssignmentPresentation
      ? [
          if (uiNonBlank(p.teacherName) case final t?)
            t.replaceAll(_commaSplit, '、'),
          if (uiNonBlank(p.score) case final s?) '分值 $s',
        ]
      : p is JudgeAssignmentPresentation
      ? [
          if (p.totalProblems > 0)
            '已交 ${p.submittedCount}/${p.totalProblems} 题',
          // 满分为 0 的题集没有计分意义，不显示“得分 0/0”。
          if (_scored(p.maxScore))
            if (uiNonBlank(p.myScore) case final s?)
              '得分 $s${uiNonBlank(p.maxScore) == null ? '' : '/${p.maxScore}'}'
            else if (uiNonBlank(p.maxScore) case final m?)
              '满分 $m',
        ]
      : const <String>[];
}

class _AssignmentDetail extends StatelessWidget {
  const _AssignmentDetail({
    required this.detail,
    required this.wide,
    this.filesAccess,
    this.onSpocSubmitWrite,
    this.pickSpocSubmitFile,
    this.writesEnabled = true,
  });
  final FeatureDetail detail;
  final bool wide;
  final SpocFilesAccess? filesAccess;
  final SpocSubmitStarter? onSpocSubmitWrite;
  final SpocSubmitFilePicker? pickSpocSubmitFile;
  final bool writesEnabled;

  @override
  Widget build(BuildContext context) {
    final p = detail.presentation;
    final submitAction = _spocSubmitAction(detail.actions);
    final (course, status, start, due) = switch (p) {
      SpocAssignmentPresentation p => (
        p.courseName,
        p.statusText,
        p.startTime,
        p.dueTime,
      ),
      JudgeAssignmentPresentation p => (
        p.courseName,
        p.statusText,
        p.startTime,
        p.dueTime,
      ),
      _ => ('', '', null, null),
    };
    Widget section(String title, List<Widget> children) => Padding(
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
                _CourseLink(detail: detail, name: course),
                if (p is SpocAssignmentPresentation &&
                    uiNonBlank(p.teacherName) != null)
                  _assignmentLine(context, '教师：${p.teacherName}'),
              ],
            ),
          ),
        ),
        section('提交信息', [
          DetailField(label: '状态', value: uiNonBlank(status) ?? '未知'),
          if (uiNonBlank(start) case final s?)
            DetailField(label: '开始时间', value: uiShortDateTime(s)),
          DetailField(
            label: '截止时间',
            value: uiNonBlank(due) == null ? '未知' : uiShortDateTime(due!),
          ),
          if (p is SpocAssignmentPresentation) ...[
            if (uiNonBlank(p.score) case final score?)
              DetailField(label: '分值', value: score),
            if (uiNonBlank(p.submittedAt) case final time?)
              DetailField(label: '提交时间', value: uiShortDateTime(time)),
          ],
          if (p is JudgeAssignmentPresentation) ...[
            if (p.totalProblems > 0)
              DetailField(
                label: '进度',
                value: '${p.submittedCount}/${p.totalProblems}',
              ),
            if (uiNonBlank(p.maxScore) case final score? when _scored(score))
              DetailField(
                label: '分数',
                value: '${uiNonBlank(p.myScore) ?? '无'} / $score',
              ),
          ],
        ]),
        if (p is SpocAssignmentPresentation)
          if (SpocAssignmentFiles(
                attachment: p.attachment,
                submittedFile: p.submittedFile,
                access: filesAccess,
              )
              case final files when !files.isEmpty)
            section('附件与提交', files.rows(context)),
        if (p is SpocAssignmentPresentation &&
            (submitAction != null ||
                uiNonBlank(p.submitUnavailableReason) != null))
          section('提交作业', [
            SpocSubmitBlock(
              action: submitAction,
              title: uiNonBlank(detail.title),
              reason: p.submitUnavailableReason,
              enabled: writesEnabled,
              pickFile: pickSpocSubmitFile,
              onSubmit: onSpocSubmitWrite,
            ),
          ]),
        if (p is SpocAssignmentPresentation)
          section('作业内容', [
            SelectableText(
              uiNonBlank(p.contentPlainText) ?? '暂无作业说明',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(height: 1.65),
            ),
          ]),
        if (p is JudgeAssignmentPresentation)
          section('题目明细', [
            if (p.problems.isEmpty)
              const Text('暂无题目明细')
            else
              _JudgeProblems(problems: p.problems, wide: wide),
          ]),
      ],
    );
  }
}

/// 只消费 Core 给出的 typed 提交资格；缺失即视为不可提交。
SpocSubmitAction? _spocSubmitAction(List<FeatureAction> actions) {
  for (final action in actions) {
    if (action is SpocSubmitAction) return action;
  }
  return null;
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
  final List<JudgeProblemPresentation> problems;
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
            for (final problem in problems)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      problem.name,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w500,
                        height: 1.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    _assignmentLine(context, problem.statusText),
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
