import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../features/academic/content.dart' show AcademicResultContent;
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import 'timeline.dart' show ExamTimeline, uiAcademicSearchValues;

/// 考试列表保留时间线布局，不把考试展示分支放回通用详情列表。
class ExamDetailList extends StatefulWidget {
  const ExamDetailList({
    required this.details,
    this.filter = '',
    this.paging = const FeatureDetailPaging(),
  });

  final List<FeatureDetail> details;
  final String filter;
  final FeatureDetailPaging paging;

  @override
  State<ExamDetailList> createState() => _ExamDetailListState();
}

class _ExamDetailListState extends State<ExamDetailList> {
  int _filterGeneration = 0;

  @override
  void didUpdateWidget(covariant ExamDetailList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) _filterGeneration++;
  }

  @override
  Widget build(BuildContext context) {
    final query = widget.filter.trim().toLowerCase();
    final details = query.isEmpty
        ? widget.details
        : widget.details
              .where(
                (detail) => <String>[
                  detail.title,
                  ...uiAcademicSearchValues(detail.presentation),
                  if (detail.subtitle case final subtitle?) subtitle,
                  for (final field in detail.fields) ...[
                    field.label,
                    field.value,
                  ],
                ].any((value) => value.toLowerCase().contains(query)),
              )
              .toList(growable: false);
    final paging = widget.paging;
    return InfiniteScroll(
      onLoadMore: paging.onLoadMore,
      loading: paging.loading,
      error: paging.error,
      hasMore: paging.hasMore,
      child: KeyedSubtree(
        key: ValueKey((paging.generation, _filterGeneration)),
        child: details.isEmpty
            ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
            : details.every((detail) => detail.presentation is ExamPresentation)
            ? ExamTimeline(details: details)
            : AcademicResultContent(feature: FeatureId.exam, details: details),
      ),
    );
  }
}
