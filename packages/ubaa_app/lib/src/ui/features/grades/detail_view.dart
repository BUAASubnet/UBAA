import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/feature_detail.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import 'flow.dart';

/// 成绩详情页承接全部学期统计读取能力。
class GradesDetailView extends FeatureDetailView {
  const GradesDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.visible,
    super.readCacheEpoch,
    super.key,
    this.loadAllGrades,
  }) : super(feature: FeatureId.grades);

  factory GradesDetailView.forPage(
    FeatureReadPage page, {
    required bool visible,
    required int readCacheEpoch,
    GradesAggregateLoader? loadAllGrades,
  }) => GradesDetailView(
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
    loadAllGrades: loadAllGrades,
  );

  final GradesAggregateLoader? loadAllGrades;

  @override
  State<FeatureDetailView> createState() => _GradesDetailViewState();
}

class _GradesDetailViewState extends FeatureDetailViewState {
  GradesDetailView get _page => widget as GradesDetailView;

  @override
  Widget wrapDetails(Widget child) => GradesFlow(
    snapshot: widget.snapshot,
    visible: widget.visible,
    cacheEpoch: widget.readCacheEpoch,
    filter: searchText,
    fallback: child,
    loader: _page.loadAllGrades,
  );
}
