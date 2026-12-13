import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/dialogs/sheet.dart'
    show UiInfoRow, UiSheetBody, showUiSheet;
import '../../shared/text.dart' show uiHiddenAcademicField;
import '../../features/exam/timeline.dart' show uiAcademicSearchValues;
import '../../theme.dart' show UbaaTheme;
import '../../write_callbacks.dart';

/// 评教列表承接课程选择、批量操作和提交按钮。
class EvaluationDetailList extends StatefulWidget {
  const EvaluationDetailList({
    required this.details,
    required this.paging,
    required this.filter,
    required this.writesEnabled,
    this.onSubmit,
  });

  final List<FeatureDetail> details;
  final FeatureDetailPaging paging;
  final String filter;
  final bool writesEnabled;
  final EvaluationSubmitStarter? onSubmit;

  @override
  State<EvaluationDetailList> createState() => _EvaluationDetailListState();
}

class _EvaluationDetailListState extends State<EvaluationDetailList> {
  int _filterGeneration = 0;
  final Set<String> _selected = <String>{};
  bool _awaitingReadback = false;

  bool get _canSubmit => widget.onSubmit != null && !_awaitingReadback;

  Future<void> _submit(List<EvaluationSubmitTarget> targets) async {
    final details = widget.details;
    final result = await widget.onSubmit!(targets);
    if (!mounted || result?.issue?.action != UiErrorAction.verify) return;
    // 核对事件可能先于回执到达。只撤下发起本次提交的旧列表。
    if (identical(widget.details, details)) {
      setState(() {
        _selected.clear();
        _awaitingReadback = true;
      });
    }
  }

  @override
  void didUpdateWidget(covariant EvaluationDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.details, oldWidget.details)) {
      _awaitingReadback = false;
    }
    if (oldWidget.filter != widget.filter) _filterGeneration++;
    _selected.removeWhere(
      (key) => !widget.details.any(
        (detail) =>
            detail.action<EvaluationSubmitAction>()?.target?.selectionKey ==
            key,
      ),
    );
  }

  List<FeatureDetail> _filtered() {
    final query = widget.filter.trim().toLowerCase();
    if (query.isEmpty) return widget.details;
    return widget.details
        .where(
          (detail) => <String>[
            detail.title,
            ...uiAcademicSearchValues(detail.presentation),
            if (detail.subtitle case final subtitle?) subtitle,
            for (final field in detail.fields) ...[field.label, field.value],
          ].any((value) => value.toLowerCase().contains(query)),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final details = _filtered();
    final paging = widget.paging;
    final targets = [
      for (final detail in widget.details)
        if (detail.action<EvaluationSubmitAction>() case final action?)
          if (action.hasCanonicalTarget) action.target,
    ].whereType<EvaluationSubmitTarget>().toList(growable: false);
    final selected = targets
        .where((target) => _selected.contains(target.selectionKey))
        .toList(growable: false);
    return Column(
      children: [
        Expanded(
          child: InfiniteScroll(
            onLoadMore: paging.onLoadMore,
            loading: paging.loading,
            error: paging.error,
            hasMore: paging.hasMore,
            child: KeyedSubtree(
              key: ValueKey((paging.generation, _filterGeneration)),
              child: details.isEmpty
                  ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
                  : _evaluationContent(details),
            ),
          ),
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
                    onPressed: !widget.writesEnabled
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
                    onPressed: !widget.writesEnabled || selected.isEmpty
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

  Widget _evaluationContent(List<FeatureDetail> details) {
    final pending = details
        .where(
          (detail) =>
              detail.presentation is! EvaluationCoursePresentation ||
              !(detail.presentation! as EvaluationCoursePresentation)
                  .isEvaluated,
        )
        .toList(growable: false);
    final done = details
        .where(
          (detail) =>
              detail.presentation is EvaluationCoursePresentation &&
              (detail.presentation! as EvaluationCoursePresentation)
                  .isEvaluated,
        )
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
              itemBuilder: (context, index) => _row(pending[index]),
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
                  children: [for (final detail in done) _row(detail)],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _row(FeatureDetail detail) {
    final presentation = detail.presentation is EvaluationCoursePresentation
        ? detail.presentation! as EvaluationCoursePresentation
        : null;
    final action = detail.action<EvaluationSubmitAction>();
    final target = action?.hasCanonicalTarget == true ? action!.target : null;
    final selected = target != null && _selected.contains(target.selectionKey);
    final theme = Theme.of(context);
    final reason =
        target == null &&
            presentation != null &&
            !presentation.isEvaluated &&
            action?.eligibility == ActionEligibility.denied
        ? '当前课程不允许提交评教。'
        : null;
    final info = IconButton(
      tooltip: '课程详情',
      icon: const Icon(Icons.info_outline),
      onPressed: () => showUiSheet<void>(
        context,
        builder: (context) => UiSheetBody(
          title: detail.title,
          children: [
            if (reason != null)
              UiInfoRow(icon: Icons.block_outlined, text: reason),
            for (final field in detail.fields)
              if (!uiHiddenAcademicField(field.label) &&
                  field.value.trim().isNotEmpty)
                UiInfoRow(
                  icon: Icons.info_outline,
                  text: field.value,
                  label: field.label,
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
              onChanged: (value) => setState(() {
                if (value == true) {
                  _selected.add(target.selectionKey);
                } else {
                  _selected.remove(target.selectionKey);
                }
              }),
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(detail.title),
              subtitle: Text(detail.subtitle ?? '教师未提供'),
              secondary: info,
            )
          : ListTile(
              leading: Icon(
                presentation?.isEvaluated == true
                    ? Icons.check_circle_outline
                    : Icons.help_outline,
              ),
              title: Text(detail.title),
              subtitle: Text(detail.subtitle ?? '教师未提供'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(presentation?.isEvaluated == true ? '已评' : '待评'),
                  info,
                ],
              ),
            ),
    );
  }
}
