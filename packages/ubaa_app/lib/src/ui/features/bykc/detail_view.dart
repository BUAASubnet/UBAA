import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/filters/feature_filters.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../write_callbacks.dart' show BykcSignStarter;
import 'agenda_conflicts.dart';
import 'detail_list.dart';
import 'display.dart' show BykcStatusChip, uiBykcDisplayStatus;
import 'section.dart';

/// 复用详情页的载入、搜索和分段布局，独立处理博雅筛选与列表。
class BykcDetailView extends FeatureDetailView {
  const BykcDetailView({
    this.filters = const BykcCourseFilters.defaults(),
    this.onFiltersChanged,
    this.filterError,
    this.agenda,
    this.chosenDetail = false,
    this.listCourse,
    this.pendingCourseId,
    this.openChosen,
    this.onWrite,
    this.onSign,
    this.paging = const FeatureDetailPaging(),
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.visible,
    super.writeBusy,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.backLabel,
    super.readCacheEpoch,
    super.key,
  }) : super(feature: FeatureId.bykc);

  factory BykcDetailView.forPage(
    FeatureReadPage page, {
    required bool visible,
    required bool writeBusy,
    required int readCacheEpoch,
    BykcCourseFilters filters = const BykcCourseFilters.defaults(),
    ValueChanged<BykcCourseFilters>? onFiltersChanged,
    String? filterError,
    BykcAgendaContext? agenda,
    bool chosenDetail = false,
    BykcCoursePresentation? listCourse,
    int? pendingCourseId,
    ValueChanged<FeatureDetail>? openChosen,
    BykcCourseWrite? onWrite,
    BykcSignStarter? onSign,
  }) => BykcDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    visible: visible,
    readCacheEpoch: readCacheEpoch,
    writeBusy: writeBusy,
    backLabel: page.backLabel,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    paging: page.paging,
    filters: filters,
    onFiltersChanged: onFiltersChanged,
    filterError: filterError,
    agenda: agenda,
    chosenDetail: chosenDetail,
    listCourse: listCourse,
    pendingCourseId: pendingCourseId,
    openChosen: openChosen,
    onWrite: onWrite,
    onSign: onSign,
  );

  final BykcCourseFilters filters;
  final ValueChanged<BykcCourseFilters>? onFiltersChanged;
  final String? filterError;
  final BykcAgendaContext? agenda;
  final bool chosenDetail;
  final BykcCoursePresentation? listCourse;
  final int? pendingCourseId;
  final ValueChanged<FeatureDetail>? openChosen;
  final BykcCourseWrite? onWrite;
  final BykcSignStarter? onSign;
  final FeatureDetailPaging paging;

  @override
  State<FeatureDetailView> createState() => _BykcDetailViewState();
}

class _BykcDetailViewState extends FeatureDetailViewState {
  BykcDetailView get _page => widget as BykcDetailView;
  bool get _catalog =>
      (widget.query?.view ?? FeatureQueryView.summary) ==
      FeatureQueryView.summary;

  @override
  bool get showsToolbar =>
      super.showsToolbar && (!_catalog || !_page.chosenDetail);

  @override
  FeatureFilterControls? get filterControls =>
      hasListFilters && !_page.chosenDetail
      ? FeatureFilterControls(
          kind: FeatureFilterKind.bykc,
          feature: FeatureId.bykc,
          query: widget.query ?? const FeatureQuery(),
          details: widget.snapshot.details,
          bykcFilters: _page.filters,
          onBykcFiltersChanged: _page.onFiltersChanged,
        )
      : null;

  @override
  Widget? get detailsNotice {
    if (_page.listCourse case final course?) {
      return BykcSection(course.courseName, [
        BykcStatusChip(uiBykcDisplayStatus(course)),
        ...bykcCourseCountLines(course),
      ]);
    }
    final error = _page.filterError;
    return error == null
        ? null
        : Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(error),
            ),
          );
  }

  @override
  String? get emptyTitle => _page.chosenDetail ? '暂时无法显示这条选课记录' : null;

  @override
  bool get allowManualRetry =>
      widget.query?.view == FeatureQueryView.bykcStatistics &&
      widget.snapshot.error?.code == UbaaErrorCode.networkError &&
      widget.snapshot.error?.resolvedRoute == ConnectionMode.direct &&
      widget.snapshot.error?.diagnostic?.reason == 'campus_network_required';

  @override
  bool get showEmptyDetails {
    final snapshot = widget.snapshot;
    final page = snapshot.pagination;
    return _catalog &&
        !_page.paging.loading &&
        _page.paging.error == null &&
        snapshot.error == null &&
        (snapshot.status == FeatureLoadStatus.success ||
            snapshot.status == FeatureLoadStatus.empty) &&
        snapshot.evidence?.origin != DataOrigin.persisted &&
        snapshot.evidence?.complete != false &&
        page != null &&
        (snapshot.status == FeatureLoadStatus.empty ||
            !(page.hasMore ?? (page.page < page.effectiveTotalPages)));
  }

  @override
  Widget buildDetails(BuildContext context) => BykcAgendaGuard(
    agenda: _page.agenda,
    details: widget.snapshot.details,
    hideConflicts: _catalog && _page.filters.hideAgendaConflicts,
    visible: widget.visible,
    onWrite: _page.onWrite,
    builder: (hidden, checkingSelection, onWrite) => BykcDetailList(
      filters: _page.filters,
      chosenDetail: _page.chosenDetail,
      pendingCourseId: _page.pendingCourseId,
      openChosen: _page.openChosen,
      onSign: _page.onSign,
      details: widget.snapshot.details,
      filter: searchText,
      conflictIds: hidden,
      endReached: showEmptyDetails,
      paging: _page.paging,
      query: widget.query ?? const FeatureQuery(),
      onQuery: widget.onQuery,
      onNavigate: widget.onNavigate,
      onWrite: onWrite,
      writesEnabled:
          (widget.snapshot.status != FeatureLoadStatus.loading ||
              _page.paging.loading) &&
          _page.pendingCourseId == null &&
          !widget.writeBusy &&
          !checkingSelection,
    ),
  );
}
