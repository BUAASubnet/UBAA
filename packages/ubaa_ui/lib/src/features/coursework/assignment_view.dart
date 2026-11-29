import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/read_navigator.dart' show FeatureReadPage;
import '../../common/filters/feature_filters.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart';
import '../../write_callbacks.dart' show SpocSubmitStarter;
import 'assignment_access.dart';
import 'assignment_content.dart';
import 'assignment_filters.dart';

/// SPOC 和希冀作业共用读状态、搜索和作业卡片。
class AssignmentDetailView extends FeatureDetailView {
  const AssignmentDetailView({
    required super.feature,
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.readCacheEpoch,
    super.writeBusy,
    super.isLanding,
    super.key,
    this.paging = const FeatureDetailPaging(),
    this.access = const AssignmentDetailAccess(),
    this.onSubmit,
  });

  factory AssignmentDetailView.forPage(
    FeatureReadPage page, {
    required AssignmentDetailAccess access,
    required bool writeBusy,
    required int readCacheEpoch,
    SpocSubmitStarter? onSubmit,
  }) => AssignmentDetailView(
    key: page.pageKey,
    feature: page.snapshot.feature,
    snapshot: page.snapshot,
    query: page.query,
    paging: page.paging,
    isLanding: page.isLanding,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    readCacheEpoch: readCacheEpoch,
    writeBusy: writeBusy,
    access: access,
    onSubmit: onSubmit,
  );

  final FeatureDetailPaging paging;
  final AssignmentDetailAccess access;
  final SpocSubmitStarter? onSubmit;

  @override
  State<FeatureDetailView> createState() => _AssignmentDetailViewState();
}

class _AssignmentDetailViewState extends FeatureDetailViewState {
  AssignmentDetailView get _page => widget as AssignmentDetailView;
  late var _filters = AssignmentListFilters(
    isSpoc: widget.feature == FeatureId.spoc,
  );
  bool get _isList =>
      (widget.query?.view ?? FeatureQueryView.summary) ==
      FeatureQueryView.summary;
  int _filterGeneration = 0;
  String _lastFilter = '';

  @override
  bool get showsToolbar =>
      !widget.isLanding &&
      (_isList || widget.query?.view == FeatureQueryView.judgeBatchDetails);

  @override
  String get searchHint => '搜索课程名称或作业标题';

  @override
  FeatureFilterControls? get filterControls => !_isList
      ? null
      : FeatureFilterControls(
          kind: FeatureFilterKind.assignments,
          feature: widget.feature,
          query: widget.query ?? const FeatureQuery(),
          details: widget.snapshot.details,
          assignmentFilters: _filters,
          onAssignmentFiltersChanged: (value) =>
              setState(() => _filters = value),
          onLoadAssignmentHistory:
              widget.feature != FeatureId.judge ||
                  widget.query?.includeExpired == true ||
                  widget.onQuery == null ||
                  widget.snapshot.status == FeatureLoadStatus.loading
              ? null
              : () => widget.onQuery!(
                  (widget.query ?? const FeatureQuery()).copyWith(
                    includeExpired: true,
                  ),
                ),
        );

  @override
  Widget buildDetails(BuildContext context) {
    final filter = _isList ? '' : searchText;
    if (_lastFilter != filter) {
      _lastFilter = filter;
      _filterGeneration++;
    }
    final source = widget.snapshot.details;
    final search = filter.trim().toLowerCase();
    final details = _isList
        ? _filters.apply(source, searchText)
        : search.isEmpty
        ? source
        : source
              .where((detail) {
                return [
                  detail.title,
                  ...uiAssignmentSearchValues(detail.presentation),
                  if (detail.subtitle case final subtitle?) subtitle,
                  for (final field in detail.fields) ...[
                    field.label,
                    field.value,
                  ],
                ].any((value) => value.toLowerCase().contains(search));
              })
              .toList(growable: false);
    final paging = _page.paging;
    return InfiniteScroll(
      onLoadMore: paging.onLoadMore,
      loading: paging.loading,
      error: paging.error,
      hasMore: paging.hasMore,
      child: KeyedSubtree(
        key: ValueKey((paging.generation, _filterGeneration)),
        child: _content(context, details),
      ),
    );
  }

  Widget _content(BuildContext context, List<FeatureDetail> details) {
    if (details.isEmpty) {
      return RefreshViewport(
        child: Center(
          child: Text(
            widget.feature == FeatureId.judge
                ? '暂无符合条件的希冀作业'
                : '暂无符合条件的 SPOC 作业',
          ),
        ),
      );
    }
    final writesEnabled =
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            _page.paging.loading) &&
        !widget.writeBusy;
    if (uiSupportsAssignmentContent(widget.feature, details)) {
      return AssignmentContent(
        details: details,
        onNavigate: widget.onNavigate,
        filesAccess: _page.access.files,
        onSpocSubmitWrite: _page.onSubmit,
        pickSpocSubmitFile: _page.access.pickFile,
        writesEnabled: writesEnabled,
      );
    }
    return ListView.separated(
      padding: UbaaTheme.pageInsets(context, top: 8),
      itemCount: details.length,
      separatorBuilder: (_, _) => const SizedBox(height: 12),
      itemBuilder: (context, index) {
        final detail = details[index];
        if (!uiSupportsAssignmentContent(widget.feature, [detail])) {
          return FeatureDetailCard(detail: detail, actions: const []);
        }
        return LayoutBuilder(
          builder: (context, constraints) => AssignmentCard(
            detail: detail,
            wide: constraints.maxWidth >= 708,
            onNavigate: widget.onNavigate,
            filesAccess: _page.access.files,
            onSpocSubmitWrite: _page.onSubmit,
            pickSpocSubmitFile: _page.access.pickFile,
            writesEnabled: writesEnabled,
          ),
        );
      },
    );
  }
}
