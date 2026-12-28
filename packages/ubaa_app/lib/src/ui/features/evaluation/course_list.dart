import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/section.dart' show UiSectionTitle;
import '../../common/state_panel.dart';
import '../../common/tag.dart';
import '../../shared/dialogs/sheet.dart'
    show UiInfoRow, UiSheetBody, showUiSheet;
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart';

/// 评教列表：直接消费 `EvaluationCoursesResponse` 与 `EvaluationCourseWriteX`。
class EvaluationCourseList extends StatefulWidget {
  const EvaluationCourseList({
    super.key,
    required this.response,
    required this.canExecuteWrites,
    this.filter = '',
    this.writeBusy = false,
    this.submitProgress,
    this.header,
    this.onSubmit,
  });

  final EvaluationCoursesResponse response;
  final String filter;
  final bool canExecuteWrites;
  final bool writeBusy;
  final ValueListenable<EvaluationSubmitProgress?>? submitProgress;
  final Widget? header;
  final EvaluationSubmitStarter? onSubmit;

  @override
  State<EvaluationCourseList> createState() => _EvaluationCourseListState();
}

class _EvaluationCourseListState extends State<EvaluationCourseList> {
  final Set<String> _selected = <String>{};
  bool _awaitingReadback = false;

  bool get _actionsEnabled => widget.canExecuteWrites && !_awaitingReadback;
  bool get _canSubmit => widget.onSubmit != null && _actionsEnabled;

  Future<void> _submit(List<EvaluationSubmitTarget> targets) async {
    if (targets.isEmpty) return;
    final response = widget.response;
    final result = await widget.onSubmit!(targets);
    if (!mounted || result?.issue?.action != UiErrorAction.verify) return;
    // 核对事件可能先于回执到达。只撤下发起本次提交的旧列表。
    if (identical(widget.response, response)) {
      setState(() {
        _selected.clear();
        _awaitingReadback = true;
      });
    }
  }

  @override
  void didUpdateWidget(covariant EvaluationCourseList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.response, oldWidget.response)) {
      _awaitingReadback = false;
    }
    final counts = widget.response.normalizedTargetCounts;
    _selected.removeWhere(
      (key) => !widget.response.courses.any((course) {
        final action = course.submitAction(
          writesEnabled: _actionsEnabled,
          normalizedTargetCounts: counts,
        );
        return action.hasCanonicalTarget && action.target!.selectionKey == key;
      }),
    );
  }

  List<EvaluationCourse> _filtered() {
    final query = widget.filter.trim().toLowerCase();
    if (query.isEmpty) return widget.response.courses;
    return widget.response.courses
        .where(
          (course) => <String>[
            course.kcmc,
            course.bpmc,
            course.id,
            course.isEvaluated ? '已评' : '待评',
          ].any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
  }

  void _toggleTarget(EvaluationSubmitTarget target) {
    if (widget.writeBusy) return;
    setState(() {
      if (!_selected.remove(target.selectionKey)) {
        _selected.add(target.selectionKey);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final courses = _filtered();
    final counts = widget.response.normalizedTargetCounts;
    final actionsByCourse = <EvaluationCourse, EvaluationSubmitAction>{
      for (final course in widget.response.courses)
        course: course.submitAction(
          writesEnabled: _actionsEnabled,
          normalizedTargetCounts: counts,
        ),
    };
    final targets = <EvaluationSubmitTarget>[
      for (final course in courses)
        if (actionsByCourse[course] case final action?
            when action.hasCanonicalTarget)
          action.target!,
    ];
    final selected = targets
        .where((target) => _selected.contains(target.selectionKey))
        .toList(growable: false);
    final controlsEnabled = _canSubmit && !widget.writeBusy;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hasSelection = selected.isNotEmpty;
    final allSelected = targets.isNotEmpty && selected.length == targets.length;
    final submitTargets = hasSelection ? selected : targets;

    return Column(
      children: [
        Expanded(
          child: courses.isEmpty
              ? const RefreshViewport(
                  child: UiStatePanel.noMatches(
                    compact: true,
                    title: '没有匹配的课程',
                  ),
                )
              : _courseSections(courses, actionsByCourse),
        ),
        if (targets.isNotEmpty && _canSubmit)
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerLow,
              border: Border(top: BorderSide(color: colors.outlineVariant)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: UbaaTheme.pageInsets(context, top: 10, bottom: 10),
                child: widget.writeBusy
                    ? _buildSubmitProgress(context)
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              hasSelection
                                  ? '已选 ${selected.length} 门'
                                  : '待评 ${targets.length} 门',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: hasSelection
                                    ? colors.primary
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: !controlsEnabled
                                ? null
                                : () => setState(() {
                                    if (allSelected) {
                                      _selected.clear();
                                    } else {
                                      _selected
                                        ..clear()
                                        ..addAll(
                                          targets.map(
                                            (target) => target.selectionKey,
                                          ),
                                        );
                                    }
                                  }),
                            child: Text(allSelected ? '取消全选' : '全选'),
                          ),
                          const SizedBox(width: 8),
                          hasSelection
                              ? FilledButton(
                                  onPressed: !controlsEnabled
                                      ? null
                                      : () => _submit(submitTargets),
                                  child: Text(
                                    selected.length == 1
                                        ? '提交评教'
                                        : '提交 ${selected.length} 门',
                                  ),
                                )
                              : FilledButton.icon(
                                  onPressed: !controlsEnabled
                                      ? null
                                      : () => _submit(submitTargets),
                                  icon: const Icon(
                                    Icons.bolt_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('一键评教'),
                                ),
                        ],
                      ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSubmitProgress(BuildContext context) {
    final listenable = widget.submitProgress;
    if (listenable == null) {
      return _progressContent(context, null);
    }
    return ValueListenableBuilder<EvaluationSubmitProgress?>(
      valueListenable: listenable,
      builder: (context, progress, _) => _progressContent(context, progress),
    );
  }

  Widget _progressContent(
    BuildContext context,
    EvaluationSubmitProgress? progress,
  ) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = progress?.currentCourse?.trim();
    final label = switch (progress) {
      null => '正在提交评教…',
      final p when current != null && current.isNotEmpty => '正在评教：$current',
      final p when p.total > 0 && p.completed >= p.total => '正在核对评教结果…',
      _ => '正在准备评教…',
    };
    final countText = progress != null && progress.total > 0
        ? '${progress.completed} / ${progress.total}'
        : null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            if (countText != null) ...[
              const SizedBox(width: 12),
              Text(
                countText,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LinearProgressIndicator(
            value: progress?.fraction,
            minHeight: 6,
            color: colors.primary,
            backgroundColor: colors.surfaceContainerHighest,
          ),
        ),
      ],
    );
  }

  Widget _courseSections(
    List<EvaluationCourse> courses,
    Map<EvaluationCourse, EvaluationSubmitAction> actionsByCourse,
  ) {
    final pending = courses
        .where((course) => !course.isEvaluated)
        .toList(growable: false);
    final done = courses
        .where((course) => course.isEvaluated)
        .toList(growable: false);
    final insets = UbaaTheme.pageInsets(context, top: 8);
    final header = widget.header;
    return CustomScrollView(
      slivers: [
        if (header != null)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              insets.top,
              insets.right,
              12,
            ),
            sliver: SliverToBoxAdapter(child: header),
          ),
        if (pending.isNotEmpty) ...[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              header == null ? insets.top : 0,
              insets.right,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: UiSectionTitle('待评课程 (${pending.length})'),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              0,
              insets.right,
              done.isEmpty ? insets.bottom : 12,
            ),
            sliver: SliverList.builder(
              itemCount: pending.length,
              itemBuilder: (context, index) => _row(
                pending[index],
                actionsByCourse[pending[index]],
                first: index == 0,
                last: index == pending.length - 1,
              ),
            ),
          ),
        ],
        if (done.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              pending.isEmpty && header == null ? insets.top : 0,
              insets.right,
              insets.bottom,
            ),
            sliver: SliverToBoxAdapter(
              child: Theme(
                data: Theme.of(
                  context,
                ).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: const PageStorageKey('evaluation-done'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 4),
                  initiallyExpanded: pending.isEmpty,
                  title: Text(
                    '已评 ${done.length} 门',
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  children: [
                    for (var i = 0; i < done.length; i++)
                      _row(
                        done[i],
                        actionsByCourse[done[i]],
                        first: i == 0,
                        last: i == done.length - 1,
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _row(
    EvaluationCourse course,
    EvaluationSubmitAction? action, {
    required bool first,
    required bool last,
  }) {
    final target = action?.hasCanonicalTarget == true ? action!.target : null;
    final selected = target != null && _selected.contains(target.selectionKey);
    final title = course.kcmc.trim().isEmpty ? '未知课程' : course.kcmc;
    final teacher = course.bpmc.trim().isEmpty ? '未知教师' : course.bpmc;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDenied =
        target == null &&
        !course.isEvaluated &&
        course.submitEligibility == ActionEligibility.denied;
    final reason = isDenied ? '当前课程暂未开放或不允许提交评教。' : null;
    final info = IconButton(
      tooltip: '课程详情',
      icon: const Icon(Icons.info_outline),
      visualDensity: VisualDensity.compact,
      onPressed: () => showUiSheet<void>(
        context,
        builder: (context) => UiSheetBody(
          title: title,
          children: [
            if (reason != null)
              UiInfoRow(icon: Icons.block_outlined, text: reason),
            UiInfoRow(
              icon: Icons.info_outline,
              text: course.isEvaluated
                  ? '已评'
                  : isDenied
                  ? '暂不可评'
                  : '待评',
              label: '状态',
            ),
            if (course.bpmc.trim().isNotEmpty)
              UiInfoRow(
                icon: Icons.person_outline,
                text: course.bpmc,
                label: '教师',
              ),
          ],
        ),
      ),
    );
    final radius = UbaaTheme.groupedRowRadius(first: first, last: last);
    final baseDecoration = UbaaTheme.groupedRowDecoration(
      colors,
      first: first,
      last: last,
    );
    final decoration = selected
        ? baseDecoration.copyWith(
            color: colors.primaryContainer.withValues(alpha: 0.45),
          )
        : baseDecoration;

    if (target != null && _canSubmit) {
      return DecoratedBox(
        decoration: decoration,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: ValueKey<String>('evaluation-${target.selectionKey}'),
            borderRadius: radius,
            onTap: widget.writeBusy ? null : () => _toggleTarget(target),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
              child: Row(
                children: [
                  Checkbox(
                    value: selected,
                    onChanged: widget.writeBusy
                        ? null
                        : (_) => _toggleTarget(target),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          teacher,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  info,
                ],
              ),
            ),
          ),
        ),
      );
    }

    final statusIcon = course.isEvaluated
        ? Icon(
            Icons.check_circle_outline,
            color: UbaaTheme.success(colors),
            size: 20,
          )
        : Icon(
            isDenied ? Icons.block_outlined : Icons.help_outline,
            color: colors.onSurfaceVariant,
            size: 20,
          );
    final statusTag = course.isEvaluated
        ? UiTag('已评', color: UbaaTheme.success(colors))
        : isDenied
        ? const UiTag('暂不可评', tone: UiTagTone.neutral)
        : const UiTag('待评', tone: UiTagTone.warning);

    return DecoratedBox(
      decoration: decoration,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
        child: Row(
          children: [
            SizedBox(width: 40, height: 40, child: Center(child: statusIcon)),
            const SizedBox(width: 4),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    teacher,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            statusTag,
            const SizedBox(width: 4),
            info,
          ],
        ),
      ),
    );
  }
}
