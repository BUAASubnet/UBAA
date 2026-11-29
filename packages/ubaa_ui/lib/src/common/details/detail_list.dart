import '../../shared/refresh.dart' show RefreshViewport;
import 'package:ubaa_ui/src/theme.dart';
import '../../shared/infinite_scroll.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';
import '../detail_fields.dart' show FeatureDetailCard;
import '../../features/academic/content.dart'
    show AcademicResultContent, uiSupportsAcademicContent;
import '../../features/coursework/course_participation.dart'
    show CourseParticipationContent, uiSupportsParticipationContent;
import '../../features/exam/timeline.dart' show uiAcademicSearchValues;
import '../../shared/text.dart' show uiNonBlank, uiHiddenAcademicField;
import '../tag.dart';

import '../../shared/dialogs/sheet.dart'
    show showUiSheet, UiSheetBody, UiInfoRow;

part 'evaluation_row.dart';
part 'evaluation_actions.dart';

/// 详情列表的本地筛选只作用于 bridge 白名单字段。
class FeatureDetailList extends StatefulWidget {
  const FeatureDetailList({
    required this.feature,
    required this.details,
    this.writesEnabled = true,
    this.filter = '',
    this.pagination,
    this.paginationGeneration = 0,
    this.loadingMore = false,
    this.moreError,
    this.hasMore = false,
    this.onLoadMore,
    this.query,
    this.onQuery,
    this.onNavigate,
    this.onFetchSigninQr,
    this.onSaveSigninQr,
    this.onCheckSigninStatus,
    this.onEvaluationWrite,
  });

  final String filter;
  final FeatureId feature;
  // 刷新中保留按钮及列表布局，只暂停旧结果携带的写入动作。
  final bool writesEnabled;
  final List<FeatureDetail> details;
  final FeaturePagination? pagination;
  final int paginationGeneration;
  final bool loadingMore, hasMore;
  final String? moreError;
  final Future<void> Function()? onLoadMore;
  final FeatureQuery? query;
  final Future<void> Function(FeatureQuery query)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final SigninCourseQrFetcher? onFetchSigninQr;
  final SigninQrImageSaver? onSaveSigninQr;
  final SigninStatusChecker? onCheckSigninStatus;
  final EvaluationSubmitStarter? onEvaluationWrite;

  @override
  State<FeatureDetailList> createState() => _FeatureDetailListState();
}

class _FeatureDetailListState extends State<FeatureDetailList> {
  int _filterGeneration = 0;
  final Set<String> _selectedEvaluationKeys = <String>{};

  @override
  void didUpdateWidget(covariant FeatureDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) {
      _filterGeneration++;
    }
    final validKeys = <String>{
      for (final detail in widget.details)
        if (_evaluationSubmitTarget(detail) case final target?)
          target.selectionKey,
    };
    _selectedEvaluationKeys.removeWhere((key) => !validKeys.contains(key));
  }

  @override
  Widget build(BuildContext context) {
    final details = _filteredDetails();
    final pendingEvaluationsByKey = <String, EvaluationSubmitTarget>{};
    for (final detail in widget.details) {
      if (_evaluationSubmitTarget(detail) case final target?) {
        pendingEvaluationsByKey.putIfAbsent(target.selectionKey, () => target);
      }
    }
    final pendingEvaluations = pendingEvaluationsByKey.values.toList(
      growable: false,
    );
    final selectedEvaluations = pendingEvaluations
        .where(
          (target) => _selectedEvaluationKeys.contains(target.selectionKey),
        )
        .toList(growable: false);
    return Column(
      children: <Widget>[
        Expanded(
          child: InfiniteScroll(
            onLoadMore: widget.onLoadMore,
            loading: widget.loadingMore,
            error: widget.moreError,
            hasMore: widget.hasMore,
            child: KeyedSubtree(
              key: ValueKey((widget.paginationGeneration, _filterGeneration)),
              child: _buildContent(context, details),
            ),
          ),
        ),
        // 选择评教课程后在底部操作，避免批量栏插在列表中间跳动。
        ..._evaluationBatchFields(
          setState,
          pendingEvaluations,
          selectedEvaluations,
        ),
      ],
    );
  }

  List<FeatureDetail> _filteredDetails() {
    final query = widget.filter.trim().toLowerCase();
    return query.isEmpty
        ? widget.details
        : widget.details
              .where((detail) {
                final values = <String>[
                  detail.title,
                  ...uiAcademicSearchValues(detail.presentation),
                  if (detail.subtitle case final subtitle?) subtitle,
                  for (final field in detail.fields) ...<String>[
                    field.label,
                    field.value,
                  ],
                ];
                return values.any(
                  (value) => value.toLowerCase().contains(query),
                );
              })
              .toList(growable: false);
  }

  Widget _buildContent(BuildContext context, List<FeatureDetail> details) {
    return details.isEmpty
        ? RefreshViewport(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [const Text('没有匹配的详情')],
              ),
            ),
          )
        : uiSupportsParticipationContent(widget.feature, details)
        ? CourseParticipationContent(
            feature: widget.feature,
            details: details,
            onFetchSigninQr: widget.onFetchSigninQr,
            onSaveSigninQr: widget.onSaveSigninQr,
            onCheckSigninStatus: widget.onCheckSigninStatus,
            evaluationRow: (detail) => _evaluationCourseRow(detail, setState),
          )
        : uiSupportsAcademicContent(widget.feature, details)
        ? AcademicResultContent(
            feature: widget.feature,
            details: details,
            query: widget.query,
            onQuery: widget.onQuery,
            onNavigate: widget.onNavigate,
          )
        : ListView.separated(
            padding: UbaaTheme.pageInsets(context, top: 8),
            itemCount: details.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) => _buildRow(details[index]),
          );
  }

  Widget _buildRow(FeatureDetail detail) {
    final evaluation = _evaluationSubmitTarget(detail);
    return FeatureDetailCard(
      detail: detail,
      actions: [
        ..._evaluationSelectionFields(setState, evaluation),
        ..._evaluationSubmitFields(evaluation),
      ],
    );
  }
}
