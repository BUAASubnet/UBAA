import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import '../../common/detail_fields.dart' show FeatureDetailCard;
import '../../common/feature_detail.dart';
import '../../common/feature_feed_controller.dart' show FeatureReadPage;
import '../../shared/refresh.dart' show RefreshViewport;
import '../../shared/schedule_values.dart' show uiIsWeeklyScheduleQuery;
import '../../theme.dart';
import '../academic/content.dart';
import 'content.dart';
import 'flow.dart' show ScheduleFlow, ScheduleFlowState;

/// 课表页沿用通用读状态，教学周选择和整学期导入由课表流程负责。
class ScheduleDetailView extends FeatureDetailView {
  const ScheduleDetailView({
    required super.snapshot,
    required super.onBack,
    required super.onRetry,
    super.query,
    super.onQuery,
    super.onNavigate,
    super.onSwitchView,
    super.visible,
    super.readCacheEpoch,
    super.paginationGeneration,
    super.key,
    this.loadTerms,
    this.loadWeeks,
    this.imports = const {},
    this.onSave,
    this.onCancelImport,
    this.flowKey,
    this.onTitle,
  }) : super(feature: FeatureId.schedule);

  factory ScheduleDetailView.forPage(
    FeatureReadPage page, {
    required bool visible,
    required int readCacheEpoch,
    Future<FeatureResult> Function(bool forceRefresh)? loadTerms,
    Future<FeatureResult> Function(String term, bool forceRefresh)? loadWeeks,
    Map<String, ScheduleImportState> imports = const {},
    Future<void> Function(String)? onSave,
    ValueChanged<String>? onCancelImport,
  }) => ScheduleDetailView(
    key: page.pageKey,
    snapshot: page.snapshot,
    query: page.query,
    visible: visible,
    readCacheEpoch: readCacheEpoch,
    onBack: page.onBack,
    onRetry: page.onRetry,
    onQuery: page.onQuery,
    onNavigate: page.onNavigate,
    onSwitchView: page.onSwitchView,
    paginationGeneration: page.paging.generation,
    loadTerms: loadTerms,
    loadWeeks: loadWeeks,
    imports: imports,
    onSave: onSave,
    onCancelImport: onCancelImport,
    flowKey: page.scheduleFlowKey,
    onTitle: page.onScheduleTitle,
  );

  final Future<FeatureResult> Function(bool forceRefresh)? loadTerms;
  final Future<FeatureResult> Function(String term, bool forceRefresh)?
  loadWeeks;
  final Map<String, ScheduleImportState> imports;
  final Future<void> Function(String)? onSave;
  final ValueChanged<String>? onCancelImport;
  final GlobalKey<ScheduleFlowState>? flowKey;
  final ValueChanged<String?>? onTitle;

  @override
  State<FeatureDetailView> createState() => _ScheduleDetailViewState();
}

class _ScheduleDetailViewState extends FeatureDetailViewState {
  ScheduleDetailView get _page => widget as ScheduleDetailView;

  ScheduleWeekOverview? get _timeline {
    final overview = widget.snapshot.overview;
    return overview is ScheduleWeekOverview ? overview : null;
  }

  @override
  Widget wrapDetails(Widget child) {
    final loadWeeks = _page.loadWeeks;
    if (loadWeeks == null) return child;
    return ScheduleFlow(
      key: _page.flowKey,
      snapshot: widget.snapshot,
      query: widget.query,
      visible: widget.visible,
      epoch: widget.readCacheEpoch,
      loadWeeks: loadWeeks,
      loadTerms: _page.loadTerms,
      imports: _page.imports,
      onSave: _page.onSave,
      onCancelImport: _page.onCancelImport,
      onTitle: _page.onTitle,
      onQuery: widget.onQuery,
      child: child,
    );
  }

  @override
  Widget buildDetails(BuildContext context) {
    final details = widget.snapshot.details;
    return KeyedSubtree(
      key: ValueKey(widget.paginationGeneration),
      child: details.isEmpty
          ? const RefreshViewport(child: Center(child: Text('没有匹配的详情')))
          : uiSupportsAcademicContent(FeatureId.schedule, details)
          ? AcademicResultContent(
              feature: FeatureId.schedule,
              details: details,
              timeline: _timeline,
              query: widget.query,
              onQuery: widget.onQuery,
              onNavigate: widget.onNavigate,
            )
          : ListView.separated(
              padding: UbaaTheme.pageInsets(context, top: 8),
              itemCount: details.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) =>
                  FeatureDetailCard(detail: details[index], actions: const []),
            ),
    );
  }

  @override
  Widget? buildEmptyDetails() {
    final snapshot = widget.snapshot;
    final readableWeek = switch (snapshot.status) {
      FeatureLoadStatus.empty ||
      FeatureLoadStatus.success ||
      FeatureLoadStatus.stale => true,
      FeatureLoadStatus.loading =>
        snapshot.updatedAt != null || uiReadableCachedContent(snapshot),
      FeatureLoadStatus.idle || FeatureLoadStatus.failure => false,
    };
    return uiIsWeeklyScheduleQuery(widget.query) && readableWeek
        ? ScheduleContent(details: const [], timeline: _timeline)
        : null;
  }
}
