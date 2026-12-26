import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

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
    this.onSubmit,
  });

  final EvaluationCoursesResponse response;
  final String filter;
  final bool canExecuteWrites;
  final bool writeBusy;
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
      for (final course in widget.response.courses)
        if (actionsByCourse[course] case final action?
            when action.hasCanonicalTarget)
          action.target!,
    ];
    final selected = targets
        .where((target) => _selected.contains(target.selectionKey))
        .toList(growable: false);
    final controlsEnabled = _canSubmit && !widget.writeBusy;
    return Column(
      children: [
        Expanded(
          child: courses.isEmpty
              ? const RefreshViewport(child: Center(child: Text('没有匹配的课程')))
              : _courseSections(courses, actionsByCourse),
        ),
        if (targets.isNotEmpty && _canSubmit)
          Material(
            color: Theme.of(context).colorScheme.surfaceContainer,
            child: Padding(
              padding: UbaaTheme.pageInsets(context, top: 8, bottom: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      selected.isEmpty
                          ? '待评 ${targets.length} 门'
                          : '已选 ${selected.length} 门',
                    ),
                  ),
                  TextButton(
                    onPressed: !controlsEnabled
                        ? null
                        : () => setState(() {
                            if (selected.length == targets.length) {
                              _selected.clear();
                            } else {
                              _selected
                                ..clear()
                                ..addAll(
                                  targets.map((target) => target.selectionKey),
                                );
                            }
                          }),
                    child: Text(
                      selected.length == targets.length ? '取消全选' : '全选',
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: !controlsEnabled || selected.isEmpty
                        ? null
                        : () => _submit(selected),
                    child: Text(
                      selected.length <= 1 ? '提交评教' : '提交 ${selected.length} 门',
                    ),
                  ),
                ],
              ),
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
    return CustomScrollView(
      slivers: [
        if (pending.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              insets.top,
              insets.right,
              done.isEmpty ? insets.bottom : 0,
            ),
            sliver: SliverList.builder(
              itemCount: pending.length,
              itemBuilder: (context, index) =>
                  _row(pending[index], actionsByCourse[pending[index]]),
            ),
          ),
        if (done.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              insets.left,
              pending.isEmpty ? insets.top : 0,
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
                  childrenPadding: EdgeInsets.zero,
                  initiallyExpanded: pending.isEmpty,
                  title: Text('已评 ${done.length} 门'),
                  children: [
                    for (final course in done)
                      _row(course, actionsByCourse[course]),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _row(EvaluationCourse course, EvaluationSubmitAction? action) {
    final target = action?.hasCanonicalTarget == true ? action!.target : null;
    final selected = target != null && _selected.contains(target.selectionKey);
    final title = course.kcmc.trim().isEmpty ? '未知课程' : course.kcmc;
    final teacher = course.bpmc.trim().isEmpty ? '未知教师' : course.bpmc;
    final theme = Theme.of(context);
    final reason =
        target == null &&
            !course.isEvaluated &&
            course.submitEligibility == ActionEligibility.denied
        ? '当前课程不允许提交评教。'
        : null;
    final info = IconButton(
      tooltip: '课程详情',
      icon: const Icon(Icons.info_outline),
      onPressed: () => showUiSheet<void>(
        context,
        builder: (context) => UiSheetBody(
          title: title,
          children: [
            if (reason != null)
              UiInfoRow(icon: Icons.block_outlined, text: reason),
            UiInfoRow(
              icon: Icons.info_outline,
              text: course.isEvaluated ? '已评' : '待评',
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
    return Card(
      color: selected ? theme.colorScheme.primaryContainer : null,
      child: target != null && _canSubmit
          ? CheckboxListTile(
              key: ValueKey<String>('evaluation-${target.selectionKey}'),
              value: selected,
              onChanged: widget.writeBusy
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _selected.add(target.selectionKey);
                      } else {
                        _selected.remove(target.selectionKey);
                      }
                    }),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(title),
              subtitle: Text(teacher),
              secondary: info,
            )
          : ListTile(
              leading: Icon(
                course.isEvaluated
                    ? Icons.check_circle_outline
                    : Icons.help_outline,
              ),
              title: Text(title),
              subtitle: Text(teacher),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [Text(course.isEvaluated ? '已评' : '待评'), info],
              ),
            ),
    );
  }
}
