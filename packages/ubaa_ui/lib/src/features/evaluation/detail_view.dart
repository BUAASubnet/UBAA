import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../common/detail_paging.dart';
import '../../common/feature_detail.dart';
import '../../common/read_navigator.dart' show FeatureReadPage;
import '../../write_callbacks.dart' show EvaluationSubmitStarter;
import 'access.dart';
import 'detail_list.dart';

/// 评教详情页承接批量评教入口。
class EvaluationDetailView extends FeatureDetailView {
  const EvaluationDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.visible,
    super.readCacheEpoch,
    super.writeBusy,
    super.key,
    this.access = const EvaluationDetailAccess(),
    this.onSubmit,
    this.paging = const FeatureDetailPaging(),
  }) : super(feature: FeatureId.evaluation);

  factory EvaluationDetailView.forPage(
    FeatureReadPage page, {
    required EvaluationDetailAccess access,
    required bool visible,
    required int readCacheEpoch,
    bool writeBusy = false,
    EvaluationSubmitStarter? onSubmit,
  }) => EvaluationDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    visible: visible,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    readCacheEpoch: readCacheEpoch,
    writeBusy: writeBusy,
    access: access,
    onSubmit: onSubmit,
    paging: page.paging,
  );

  final EvaluationDetailAccess access;
  final EvaluationSubmitStarter? onSubmit;
  final FeatureDetailPaging paging;

  @override
  State<FeatureDetailView> createState() => _EvaluationDetailViewState();
}

class _EvaluationDetailViewState extends FeatureDetailViewState {
  EvaluationDetailView get _page => widget as EvaluationDetailView;

  @override
  Widget buildDetails(BuildContext context) => EvaluationDetailList(
    details: widget.snapshot.details,
    paging: _page.paging,
    filter: searchText,
    writesEnabled:
        (widget.snapshot.status != FeatureLoadStatus.loading ||
            _page.paging.loading) &&
        widget.snapshot.status != FeatureLoadStatus.stale &&
        widget.snapshot.evidence?.complete != false &&
        widget.snapshot.evidence?.origin != DataOrigin.persisted &&
        !widget.writeBusy,
    onSubmit: _page.onSubmit,
  );
}
