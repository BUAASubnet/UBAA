import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../common/filters/feature_filters.dart';
import '../../shared/infinite_scroll.dart';
import '../../shared/refresh.dart' show RefreshViewport;
import '../../theme.dart';
import '../../write_callbacks.dart'
    show SpocSubmitFilePicker, SpocSubmitStarter;
import 'assignment_content.dart';
import 'assignment_filters.dart';
import 'spoc_files_access.dart' show SpocFilesAccess;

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
    super.key,
    this.paging = const FeatureDetailPaging(),
    this.files,
    this.onSubmit,
    this.pickFile,
  });

  factory AssignmentDetailView.forPage(
    FeatureReadPage page, {
    required bool writeBusy,
    required int readCacheEpoch,
    SpocFilesAccess? files,
    SpocSubmitStarter? onSubmit,
    SpocSubmitFilePicker? pickFile,
  }) => AssignmentDetailView(
    key: page.pageKey,
    feature: page.snapshot.feature,
    snapshot: page.snapshot,
    query: page.query,
    paging: page.paging,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    readCacheEpoch: readCacheEpoch,
    writeBusy: writeBusy,
    files: files,
    onSubmit: onSubmit,
    pickFile: pickFile,
  );

  final FeatureDetailPaging paging;
  final SpocFilesAccess? files;
  final SpocSubmitStarter? onSubmit;
  final SpocSubmitFilePicker? pickFile;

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
  FeatureFilterControls? get filterControls => !hasListFilters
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
        filesAccess: _page.files,
        onSpocSubmitWrite: _page.onSubmit,
        pickSpocSubmitFile: _page.pickFile,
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
            filesAccess: _page.files,
            onSpocSubmitWrite: _page.onSubmit,
            pickSpocSubmitFile: _page.pickFile,
            writesEnabled: writesEnabled,
          ),
        );
      },
    );
  }
}
