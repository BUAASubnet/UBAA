import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../features/schedule/flow.dart' show ScheduleFlowState;
import 'detail_paging.dart';
import 'feature_detail.dart' show FeatureDetailViewState;
import 'paged_results.dart';

class ReadFrame {
  ReadFrame(
    this.id,
    this.snapshot,
    this.query, {
    this.isLanding = false,
    this.navigationQuery,
    this.bykcChosenKey,
    this.bykcChosenParentId,
    this.bykcCatalog,
  }) : menuSnapshot = FeatureSnapshot(feature: snapshot.feature);
  FeatureSnapshot? bykcCatalog;
  BykcCoursePresentation? get bykcListCourse {
    final catalog = bykcCatalog;
    if (snapshot.status != FeatureLoadStatus.loading ||
        snapshot.details.isNotEmpty ||
        catalog == null ||
        catalog.status != FeatureLoadStatus.success ||
        catalog.evidence?.origin == DataOrigin.persisted ||
        catalog.resolvedRoute == null ||
        snapshot.resolvedRoute != null &&
            catalog.resolvedRoute != snapshot.resolvedRoute)
      return null;
    final matches = catalog.details
        .map((detail) => detail.presentation)
        .whereType<BykcCoursePresentation>()
        .where((course) => '${course.id}' == query?.courseId)
        .toList();
    return matches.length == 1 ? matches.single : null;
  }

  final bool isLanding;

  /// 进行中的续载被选退课打断。
  bool moreInterrupted = false;
  String? scheduleTitle;
  final FeatureQuery? navigationQuery;
  final FeatureSnapshot menuSnapshot;
  (int, int)? bykcChosenKey;
  final int? bykcChosenParentId;
  FeatureSnapshot? _chosenSource, _chosenSnapshot;
  FeatureSnapshot get visibleSnapshot {
    if (isLanding) return menuSnapshot;
    final key = bykcChosenKey;
    if (key == null) return snapshot;
    if (!identical(_chosenSource, snapshot)) {
      final matches = snapshot.details
          .where(
            (d) =>
                d.presentation is BykcChosenPresentation &&
                (
                      (d.presentation! as BykcChosenPresentation).recordId,
                      (d.presentation! as BykcChosenPresentation).courseId,
                    ) ==
                    key,
          )
          .toList();
      final unique = matches.length == 1;
      final full = unique
          ? (matches.single.presentation! as BykcChosenPresentation).fullDetail
          : null;
      final complete = full?.id == key.$2 && full?.supplement != null;
      _chosenSource = snapshot;
      if (unique && snapshot.status == FeatureLoadStatus.success && !complete) {
        _chosenSnapshot = snapshot.copyWith(
          status: FeatureLoadStatus.failure,
          clearDetails: true,
          clearPagination: true,
          error:
              snapshot.error ??
              const UiError(
                code: UbaaErrorCode.upstreamChanged,
                title: '详情读取失败',
                message: '详情未加载，请刷新。',
                retryable: true,
              ),
        );
        return _chosenSnapshot!;
      }
      _chosenSnapshot = snapshot.copyWith(
        details: unique
            ? snapshot.status == FeatureLoadStatus.stale
                  ? readonlyFeatureDetails(matches)
                  : matches
            : const [],
        clearPagination: true,
        status: !unique && snapshot.status == FeatureLoadStatus.success
            ? FeatureLoadStatus.empty
            : snapshot.status,
      );
    }
    return _chosenSnapshot!;
  }

  final feed = PagedResults();
  int paginationGeneration = 0;
  void resetFeed({bool preservePosition = false}) {
    feed.reset();
    if (!preservePosition) paginationGeneration++;
  }

  int? requestingMoreGeneration;
  bool get requestingMore => requestingMoreGeneration == feed.generation;
  bool needsReload = false;
  Widget? cachedChild;
  final pageKey = GlobalKey<FeatureDetailViewState>();
  final scheduleFlowKey = GlobalKey<ScheduleFlowState>();
  final int id;
  FeatureSnapshot snapshot;
  FeatureQuery? query;
}

class FeatureReadPage {
  const FeatureReadPage({
    required this.pageKey,
    required this.paging,
    required this.isLanding,
    required this.isCurrent,
    required this.snapshot,
    required this.query,
    required this.backLabel,
    required this.onBack,
    required this.onRetry,
    this.onQuery,
    this.onNavigate,
    required this.bykc,
    this.onScheduleTitle,
    this.scheduleFlowKey,
    this.onSwitchView,
  });
  final ValueChanged<String?>? onScheduleTitle;
  final GlobalKey<ScheduleFlowState>? scheduleFlowKey;
  final ValueChanged<FeatureQueryView>? onSwitchView;
  final FeatureDetailPaging paging;
  final ({
    bool chosenDetail,
    BykcCoursePresentation? listCourse,
    ValueChanged<FeatureDetail> openChosen,
  })
  bykc;
  final GlobalKey<FeatureDetailViewState> pageKey;
  final bool isLanding;
  final bool isCurrent;
  final FeatureSnapshot snapshot;
  final FeatureQuery? query;
  final String backLabel;
  final VoidCallback onBack;
  final Future<void> Function() onRetry;
  final Future<void> Function(FeatureQuery)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
}
