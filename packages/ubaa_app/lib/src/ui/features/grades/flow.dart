import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/state_panel.dart';
import '../../shared/layout/period_switcher.dart' show UiPeriodSwitcher;
import '../../theme.dart';
import 'cards.dart' show GradeCard, GradeSummaryCard;

enum GradeScoreFilter { all, scored, missing }

/// 成绩统计卡与课程列表共用滚动区域，本地筛选与搜索不改变完整学期统计。
class GradesFlow extends StatefulWidget {
  const GradesFlow({
    super.key,
    required this.currentData,
    required this.pageBuilder,
    required this.isLoading,
    required this.visible,
    required this.cacheEpoch,
    required this.filter,
    this.scoreFilter = GradeScoreFilter.all,
    this.onResetFilter,
    this.initialTermCode,
    this.loader,
  });

  final GradeData? currentData;
  final Widget Function(Widget? content) pageBuilder;
  final bool isLoading;
  final bool visible;
  final int cacheEpoch;
  final String filter;
  final GradeScoreFilter scoreFilter;
  final VoidCallback? onResetFilter;
  final String? initialTermCode;
  final GradesAggregateLoader? loader;

  @override
  State<GradesFlow> createState() => GradesFlowState();
}

class GradesFlowState extends State<GradesFlow> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  GradesAggregate? _aggregate;
  bool _loading = false, _scheduled = false;
  int _serial = 0;
  String? _selectedTermCode;

  @override
  void initState() {
    super.initState();
    _selectedTermCode = widget.initialTermCode;
    _schedule();
  }

  @override
  void didUpdateWidget(covariant GradesFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_scroll.hasClients &&
        (oldWidget.filter != widget.filter ||
            oldWidget.scoreFilter != widget.scoreFilter)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      _serial++;
      _aggregate = null;
      _loading = false;
      _selectedTermCode = widget.initialTermCode;
    }
    _schedule();
  }

  Future<void> reload({required bool force}) => _load(force: force);

  void _schedule() {
    if (_scheduled ||
        !widget.visible ||
        _loading ||
        widget.loader == null ||
        _aggregate != null) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && widget.visible && !_loading) {
        unawaited(_load(force: false));
      }
    });
  }

  Future<void> _load({required bool force}) async {
    final loader = widget.loader;
    if (loader == null) return;
    final serial = ++_serial;
    setState(() => _loading = true);
    GradesAggregate result;
    try {
      result = await loader(force, (value) {
        if (!mounted || serial != _serial) return;
        setState(() => _aggregate = value);
      });
    } on Object {
      result = const GradesAggregate(
        error: UiError(
          code: UbaaErrorCode.internalError,
          title: '统计暂不可用',
          message: '暂时无法读取全部学期，请稍后重试。',
        ),
      );
    }
    if (!mounted || serial != _serial) return;
    setState(() {
      _aggregate = result;
      _loading = false;
    });
  }

  bool _matchesScoreFilter(Grade grade) => switch (widget.scoreFilter) {
    GradeScoreFilter.all => true,
    GradeScoreFilter.scored => grade.hasScore,
    GradeScoreFilter.missing => !grade.hasScore,
  };

  @override
  Widget build(BuildContext context) => widget.pageBuilder(_content(context));

  Widget? _content(BuildContext context) {
    final aggregate = _aggregate;
    final terms = aggregate?.terms ?? const <GradeTermRead>[];
    final savedCurrent =
        terms
            .where(
              (term) =>
                  term.code == aggregate?.currentTermCode &&
                  term.displayData != null,
            )
            .firstOrNull ??
        terms.where((term) => term.displayData != null).firstOrNull;
    final current =
        widget.currentData != null &&
            (widget.currentData!.termCode.trim().isNotEmpty ||
                widget.currentData!.grades.isNotEmpty ||
                widget.currentData!.statistics != null ||
                widget.currentData!.undergraduateStatistics != null)
        ? widget.currentData
        : savedCurrent?.displayData ?? widget.currentData;

    if (current == null) {
      if (aggregate == null || aggregate.error != null) {
        return null;
      }
      return ListView(
        padding: UbaaTheme.pageInsets(context, top: 8),
        children: [
          GradeSummaryCard(
            title: '成绩总览',
            statistics: aggregate.statistics,
            showCourseAndCredits: true,
            notice: _gradesAggregateNotice(aggregate, _loading),
          ),
        ],
      );
    }

    final currentCode =
        aggregate?.currentTermCode ?? widget.currentData?.termCode.trim();
    final selectedCode = terms.any((term) => term.code == _selectedTermCode)
        ? _selectedTermCode!
        : current.termCode.trim();
    final termIndex = terms.indexWhere((t) => t.code == selectedCode);
    final hasTerms = terms.length > 1;
    final activeTerm = termIndex >= 0 ? terms[termIndex] : null;
    final isCurrentTerm = activeTerm == null || activeTerm.code == currentCode;
    final currentSuffix = !current.isGraduate ? '（本学期）' : '';
    final activeData =
        activeTerm != null && activeTerm.code != current.termCode.trim()
        ? activeTerm.displayData
        : current;
    final canPrev = hasTerms && termIndex > 0;
    final canNext = hasTerms && termIndex >= 0 && termIndex < terms.length - 1;

    final theme = Theme.of(context);
    final filter = widget.filter.trim().toLowerCase();
    final rawGrades = activeData?.grades ?? const <Grade>[];
    final grades = rawGrades
        .where(
          (grade) =>
              _matchesScoreFilter(grade) &&
              (filter.isEmpty ||
                  grade.searchValues.any(
                    (value) => value.toLowerCase().contains(filter),
                  )),
        )
        .toList(growable: false);

    final header = <Widget>[
      if (!_loading && activeTerm?.effectiveError != null && activeData != null)
        Card(
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: UiInlineRetry(
              message: '学期成绩更新失败，已保留上次读取的成绩。',
              error: activeTerm?.effectiveError,
              onRetry: () => _load(force: true),
            ),
          ),
        ),
      if (widget.loader != null || hasTerms) ...[
        UiPeriodSwitcher(
          prevTooltip: '上一学期',
          nextTooltip: '下一学期',
          onPrev: canPrev
              ? () => setState(
                  () => _selectedTermCode = terms[termIndex - 1].code,
                )
              : null,
          onNext: canNext
              ? () => setState(
                  () => _selectedTermCode = terms[termIndex + 1].code,
                )
              : null,
          // 只包住学期名，菜单贴着文字弹出，而不是对齐整条的一端。
          centerChild: PopupMenuButton<String>(
            tooltip: '选择学期',
            enabled: hasTerms,
            initialValue: selectedCode,
            onSelected: (code) => setState(() => _selectedTermCode = code),
            itemBuilder: (context) => [
              for (final term in terms)
                PopupMenuItem(
                  value: term.code,
                  child: Row(
                    children: [
                      if (term.code == selectedCode)
                        Icon(
                          Icons.check,
                          size: 18,
                          color: theme.colorScheme.primary,
                        )
                      else
                        const SizedBox(width: 18),
                      const SizedBox(width: 8),
                      Text(term.name),
                      if (term.code == currentCode)
                        Text(
                          currentSuffix,
                          style: TextStyle(
                            color: theme.colorScheme.primary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      isCurrentTerm
                          ? '${activeTerm?.name ?? selectedCode}$currentSuffix'
                          : activeTerm.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 4),
                  const Icon(Icons.arrow_drop_down, size: 20),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
      ],
      GradeSummaryCard(
        title: isCurrentTerm
            ? ((activeData?.isGraduate ?? false) ? '最近有成绩的学期' : '本学期')
            : activeTerm.name,
        statistics: activeData?.summary,
        showCourseAndCredits: true,
        overallTitle: '全部学期',
        overall: aggregate?.statistics,
        overallLoading:
            (_loading || widget.loader != null) && aggregate == null,
        notice: aggregate != null
            ? _gradesAggregateNotice(aggregate, _loading || widget.isLoading)
            : widget.loader == null
            ? '全部学期统计暂不可用'
            : null,
        onRetry:
            widget.loader != null &&
                !_loading &&
                aggregate != null &&
                !aggregate.isComplete
            ? () => _load(force: false)
            : null,
      ),
      const SizedBox(height: 12),
      if (grades.isEmpty)
        rawGrades.isEmpty
            ? const UiStatePanel(
                compact: true,
                icon: Icons.inbox_outlined,
                title: '暂无成绩查询数据',
              )
            : UiStatePanel.noMatches(
                compact: true,
                title: '没有匹配的成绩',
                action: widget.onResetFilter != null ? '显示全部' : null,
                onReset: widget.onResetFilter,
              ),
    ];

    return ListView.builder(
      key: const PageStorageKey('grades-list'),
      controller: _scroll,
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: header.length + grades.length,
      itemBuilder: (context, index) => index < header.length
          ? header[index]
          : Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: GradeCard(grade: grades[index - header.length]),
            ),
    );
  }
}

String? _gradesAggregateNotice(GradesAggregate aggregate, bool loading) {
  final lines = <String>[];
  if (loading) return null;
  if (aggregate.error case final error?) lines.add(error.message);
  if (!aggregate.isComplete) lines.add(aggregate.partialNotice);
  return lines.isEmpty ? null : lines.join('\n');
}
