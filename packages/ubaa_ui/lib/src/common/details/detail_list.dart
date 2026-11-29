import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../write_callbacks.dart'
    show SigninCourseQrFetcher, SigninQrImageSaver, SigninStatusChecker;
import '../../features/academic/content.dart'
    show AcademicResultContent, uiSupportsAcademicContent;
import '../../features/coursework/course_participation.dart'
    show CourseParticipationContent, uiSupportsParticipationContent;
import '../../features/exam/timeline.dart' show uiAcademicSearchValues;
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart' show UbaaTheme;
import '../detail_fields.dart' show FeatureDetailCard;

/// 通用详情列表只承接通用字段、学业卡片和分页。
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
  });

  final FeatureId feature;
  final List<FeatureDetail> details;
  final bool writesEnabled;
  final String filter;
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

  @override
  State<FeatureDetailList> createState() => _FeatureDetailListState();
}

class _FeatureDetailListState extends State<FeatureDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant FeatureDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _filterGeneration++;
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
                  for (final field in detail.fields) ...[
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

  @override
  Widget build(BuildContext context) {
    final details = _filteredDetails();
    return InfiniteScroll(
      onLoadMore: widget.onLoadMore,
      loading: widget.loadingMore,
      error: widget.moreError,
      hasMore: widget.hasMore,
      child: KeyedSubtree(
        key: ValueKey((widget.paginationGeneration, _filterGeneration)),
        child: details.isEmpty
            ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
            : widget.feature == FeatureId.signin &&
                  uiSupportsParticipationContent(widget.feature, details)
            ? CourseParticipationContent(
                feature: widget.feature,
                details: details,
                onFetchSigninQr: widget.onFetchSigninQr,
                onSaveSigninQr: widget.onSaveSigninQr,
                onCheckSigninStatus: widget.onCheckSigninStatus,
                evaluationRow: (_) => const SizedBox.shrink(),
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
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, index) => FeatureDetailCard(
                  detail: details[index],
                  actions: const [],
                ),
              ),
      ),
    );
  }
}
