import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/filters/feature_filters.dart';
import '../../common/read_navigator.dart' show FeatureReadPage;
import 'agenda_conflicts.dart';
import 'detail_access.dart';
import 'detail_list.dart';
import 'display.dart' show BykcStatusChip, uiBykcDisplayStatus;
import 'section.dart';

/// 复用详情页的载入、搜索和分段布局，独立处理博雅筛选与列表。
class BykcDetailView extends FeatureDetailView {
  const BykcDetailView({
    this.access = const BykcDetailAccess(),
    this.paging = const FeatureDetailPaging(),
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.isLanding,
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
    required BykcDetailAccess access,
    required bool visible,
    required bool writeBusy,
    required int readCacheEpoch,
  }) => BykcDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    isLanding: page.isLanding,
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
    access: access,
  );

  final BykcDetailAccess access;
  final FeatureDetailPaging paging;

  @override
  State<FeatureDetailView> createState() => _BykcDetailViewState();
}

class _BykcDetailViewState extends FeatureDetailViewState {
  BykcDetailView get _page => widget as BykcDetailView;
  BykcDetailAccess get _access => _page.access;
  bool get _catalog =>
      (widget.query?.view ?? FeatureQueryView.summary) ==
      FeatureQueryView.summary;

  @override
  bool get showsToolbar =>
      !widget.isLanding &&
      ((_catalog && !_access.chosenDetail) ||
          widget.query?.view == FeatureQueryView.bykcChosenCourses);

  @override
  String get searchHint => '搜索课程、教师或地点';

  @override
  FeatureFilterControls? get filterControls => _catalog && !_access.chosenDetail
      ? FeatureFilterControls(
          kind: FeatureFilterKind.bykc,
          feature: FeatureId.bykc,
          query: widget.query ?? const FeatureQuery(),
          details: widget.snapshot.details,
          bykcFilters: _access.filters,
          onBykcFiltersChanged: _access.onFiltersChanged,
        )
      : null;

  @override
  Widget? get detailsNotice {
    if (_access.listCourse case final course?) {
      return BykcSection(course.courseName, [
        BykcStatusChip(uiBykcDisplayStatus(course)),
        ...bykcCourseCountLines(course),
      ]);
    }
    final error = _access.filterError;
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
  String? get emptyTitle => _access.chosenDetail ? '暂时无法显示这条选课记录' : null;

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
    agenda: _access.agenda,
    details: widget.snapshot.details,
    hideConflicts: _catalog && _access.filters.hideAgendaConflicts,
    visible: widget.visible,
    onWrite: _access.write,
    builder: (hidden, checkingSelection, onWrite) => BykcDetailList(
      access: _access,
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
          _access.pendingCourseId == null &&
          !widget.writeBusy &&
          !checkingSelection,
    ),
  );
}
