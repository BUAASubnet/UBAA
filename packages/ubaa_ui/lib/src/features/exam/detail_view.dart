import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/filters/feature_filters.dart';
import '../../common/read_navigator.dart' show FeatureReadPage;
import 'access.dart';
import 'detail_list.dart';

/// 考试详情页负责学期选择和考试列表。
class ExamDetailView extends FeatureDetailView {
  const ExamDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.visible,
    super.isLanding,
    super.backLabel,
    super.readCacheEpoch,
    super.key,
    this.access = const ExamDetailAccess(),
    this.paging = const FeatureDetailPaging(),
  }) : super(feature: FeatureId.exam);

  factory ExamDetailView.forPage(
    FeatureReadPage page, {
    required ExamDetailAccess access,
    required bool visible,
    required int readCacheEpoch,
  }) => ExamDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    visible: visible,
    isLanding: page.isLanding,
    backLabel: page.backLabel,
    readCacheEpoch: readCacheEpoch,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    paging: page.paging,
    access: access,
  );

  final ExamDetailAccess access;
  final FeatureDetailPaging paging;

  @override
  State<FeatureDetailView> createState() => _ExamDetailViewState();
}

class _ExamDetailViewState extends FeatureDetailViewState {
  ExamDetailView get _page => widget as ExamDetailView;

  @override
  FeatureFilterControls? get filterControls {
    final kind = uiFeatureFilterKind(FeatureId.exam, widget.query);
    if (kind == null) return null;
    return FeatureFilterControls(
      kind: kind,
      feature: FeatureId.exam,
      query: widget.query ?? const FeatureQuery(),
      details: widget.snapshot.details,
      onQuery: widget.onQuery,
      onLoadAcademicTerms: _page.access.loadTerms,
      readCacheEpoch: () => widget.readCacheEpoch,
    );
  }

  @override
  Widget buildDetails(BuildContext context) => ExamDetailList(
    details: widget.snapshot.details,
    filter: searchText,
    paging: _page.paging,
  );
}
