import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:ubaa_app/domain.dart';
import '../features/schedule/flow.dart' show ScheduleFlowState;
import '../shared/schedule_values.dart' show uiIsWeeklyScheduleQuery;
import 'detail_paging.dart';
import 'feature_detail.dart'
    show FeatureDetailViewState, uiReadableCachedContent;
import 'landing_menu.dart' show uiReadPageTitle, uiShowsFeatureTabs;
import 'paged_results.dart';

/// 单个功能路由页交给业务 `*DetailView` 的统一参数包。
class FeatureReadPage {
  const FeatureReadPage({
    required this.pageKey,
    required this.paging,
    required this.isCurrent,
    required this.snapshot,
    required this.query,
    required this.backLabel,
    required this.onBack,
    required this.onRetry,
    this.onQuery,
    this.onNavigate,
    this.onScheduleTitle,
    this.scheduleFlowKey,
    this.onSwitchView,
  });

  final ValueChanged<String?>? onScheduleTitle;
  final GlobalKey<ScheduleFlowState>? scheduleFlowKey;
  final ValueChanged<FeatureQueryView>? onSwitchView;
  final FeatureDetailPaging paging;
  final GlobalKey<FeatureDetailViewState> pageKey;
  final bool isCurrent;
  final FeatureSnapshot snapshot;
  final FeatureQuery? query;
  final String backLabel;
  final VoidCallback onBack;
  final Future<void> Function() onRetry;
  final Future<void> Function(FeatureQuery)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
}

bool uiIsAssignmentFeature(FeatureId feature) =>
    feature == FeatureId.spoc || feature == FeatureId.judge;

bool uiIsAssignmentDetailSnapshot(
  FeatureSnapshot snapshot,
  FeatureQuery? query,
) {
  if (!uiIsAssignmentFeature(snapshot.feature)) return false;
  if (const {
    FeatureQueryView.spocDetail,
    FeatureQueryView.judgeDetail,
    FeatureQueryView.judgeBatchDetails,
  }.contains(query?.view)) {
    return true;
  }
  return snapshot.details.any(
    (detail) => switch (detail.presentation) {
      SpocAssignmentPresentation p => p.isDetail,
      JudgeAssignmentPresentation p => p.isDetail,
      _ => false,
    },
  );
}

/// 判断当前快照是否只包含详情页内容（重新从功能入口打开时应恢复列表/目录页）。
bool uiIsDetailOnlySnapshot(FeatureSnapshot snapshot, FeatureQuery? query) {
  if (uiIsAssignmentDetailSnapshot(snapshot, query)) return true;
  if ((snapshot.feature == FeatureId.cgyy ||
          snapshot.feature == FeatureId.hangzhouCgyy) &&
      query?.view == FeatureQueryView.cgyyOrderDetail) {
    return true;
  }
  return false;
}

/// 单个功能路由页的读取、分页、恢复重放与缓存失效控制器。
class FeatureFeedController extends ChangeNotifier {
  FeatureFeedController({
    required FeatureSnapshot initialSnapshot,
    required FeatureQuery? initialQuery,
    this.onQuerySaved,
  }) : _snapshot = initialSnapshot,
       _query = initialQuery;

  final ValueChanged<FeatureQuery>? onQuerySaved;

  final PagedResults feed = PagedResults();
  int paginationGeneration = 0;
  int? requestingMoreGeneration;
  bool get requestingMore => requestingMoreGeneration == feed.generation;
  bool moreInterrupted = false;
  bool needsReload = false;
  int? _externalAfterRevision;
  bool _disposed = false;

  FeatureSnapshot _snapshot;
  FeatureQuery? _query;
  String? scheduleTitle;

  final pageKey = GlobalKey<FeatureDetailViewState>();
  final scheduleFlowKey = GlobalKey<ScheduleFlowState>();

  FeatureSnapshot get snapshot => _snapshot;
  FeatureQuery? get query => _query;

  FeatureSnapshot get visibleSnapshot => _snapshot;

  String get pageTitle {
    final visible = visibleSnapshot;
    if (visible.feature == FeatureId.schedule) return '课表';
    return scheduleTitle ?? uiReadPageTitle(visible.feature, _query);
  }

  bool get canLoadMore {
    if (feed.snapshot != null) return feed.hasMore;
    final page = _snapshot.pagination;
    return _snapshot.status == FeatureLoadStatus.success &&
        _snapshot.evidence?.complete != false &&
        _snapshot.evidence?.origin != DataOrigin.persisted &&
        page != null &&
        (page.hasMore ?? (page.page < page.effectiveTotalPages));
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void resetFeed({bool preservePosition = false}) {
    feed.reset();
    if (!preservePosition) paginationGeneration++;
  }

  void selectScheduleTerm() => scheduleFlowKey.currentState?.selectTerm();

  void updateScheduleTitle(String? title) {
    if (scheduleTitle == title) return;
    scheduleTitle = title;
    _notify();
  }

  void failRefresh(UiError error, {FeatureQuery? query}) {
    resetFeed(preservePosition: true);
    needsReload = false;
    if (query != null) _query = query;
    _externalAfterRevision = null;
    _snapshot = _snapshot.copyWith(
      status: FeatureLoadStatus.stale,
      details: readonlyFeatureDetails(_snapshot.details),
      error: error,
    );
    _notify();
  }

  bool applyEpochInvalidation({
    required Object oldCacheEpoch,
    required Object newCacheEpoch,
    required int oldBusinessEpoch,
    required int newBusinessEpoch,
    required int oldRequestRevision,
    required bool visible,
  }) {
    var changed = false;
    if (oldBusinessEpoch != newBusinessEpoch) {
      resetFeed();
      needsReload = false;
      _snapshot = FeatureSnapshot(
        feature: _snapshot.feature,
        readContext: _snapshot.readContext,
      );
      _externalAfterRevision = null;
      changed = true;
    }
    if (oldCacheEpoch != newCacheEpoch) {
      if (!(_snapshot.feature == FeatureId.schedule &&
          uiIsWeeklyScheduleQuery(_query) &&
          _snapshot.evidence?.complete == true)) {
        feed.cancelPending();
        _snapshot = _snapshot.copyWith(
          status: _snapshot.details.isNotEmpty || _snapshot.overview != null
              ? FeatureLoadStatus.stale
              : _snapshot.status,
          details: readonlyFeatureDetails(_snapshot.details),
          overview: readonlyFeatureOverview(_snapshot.overview),
        );
        if (!visible) needsReload = true;
        _externalAfterRevision = oldRequestRevision;
        changed = true;
      }
    }
    if (changed) _notify();
    return changed;
  }

  /// 接收宿主推送的新快照；返回是否需要调度恢复分页重读。
  bool acceptIncomingSnapshot(
    FeatureSnapshot incoming, {
    required bool sameIdentity,
    bool isCurrentRoute = true,
  }) {
    final context = incoming.readContext;
    if (PagedResults.supports(incoming.feature, _query) &&
        _externalAfterRevision != null &&
        (context?.requestRevision ?? -1) <= _externalAfterRevision!) {
      return false;
    }
    if (context != null &&
        _externalAfterRevision != null &&
        context.requestRevision > _externalAfterRevision!) {
      _externalAfterRevision = null;
      if (!context.hasSameQuery(_query)) {
        // 仅当前可见的非子路由接受宿主主动切查询，后台路由不得被子页查询替换。
        if (isCurrentRoute) {
          _query = context.query;
          resetFeed();
          _snapshot = incoming;
          _notify();
        }
        return false;
      }
    }
    if (!sameIdentity && (context == null || context.hasSameQuery(_query))) {
      needsReload = false;
      _snapshot = feed.accept(incoming, _query);
      _notify();
      return incoming.status != FeatureLoadStatus.loading;
    }
    return false;
  }

  Future<void> runQuery(
    FeatureQuery nextQuery, {
    required Future<void> Function(FeatureQuery)? onQuery,
    bool saveToMemory = true,
  }) async {
    if (onQuery == null) return;
    _externalAfterRevision = null;
    final previousQuery = _query ?? const FeatureQuery();
    final switchingScheduleWeek =
        _snapshot.feature == FeatureId.schedule &&
        uiIsWeeklyScheduleQuery(previousQuery) &&
        uiIsWeeklyScheduleQuery(nextQuery);
    resetFeed(preservePosition: switchingScheduleWeek);
    needsReload = false;
    if (_query == null || !nextQuery.hasSameParameters(_query!)) {
      scheduleTitle = null;
    }
    _query = nextQuery;
    if (saveToMemory) onQuerySaved?.call(nextQuery);
    _notify();
    await onQuery(nextQuery);
  }

  Future<void> switchView(
    FeatureQueryView view, {
    required Future<void> Function(FeatureQuery)? onQuery,
  }) async {
    if (onQuery == null) return;
    _externalAfterRevision = null;
    resetFeed();
    needsReload = false;
    scheduleTitle = null;
    final nextQuery = FeatureQuery(view: view);
    _query = nextQuery;
    _snapshot = FeatureSnapshot(
      feature: _snapshot.feature,
      status: FeatureLoadStatus.loading,
    );
    onQuerySaved?.call(nextQuery);
    _notify();
    await onQuery(nextQuery);
  }

  Future<void> refreshCurrent({
    required Future<void> Function() onRetry,
    required Future<void> Function(FeatureQuery)? onQuery,
  }) {
    final detailsRefresh = pageKey.currentState?.refreshDetails();
    if (detailsRefresh != null) return detailsRefresh;
    if (onQuery != null && PagedResults.supports(_snapshot.feature, _query)) {
      return runQuery(
        (_query ?? const FeatureQuery()).copyWith(
          page: PagedResults.firstPage(_snapshot.feature),
          fullRefresh: true,
        ),
        onQuery: onQuery,
      );
    }
    return _query == null || onQuery == null
        ? onRetry()
        : runQuery(_query!.copyWith(fullRefresh: true), onQuery: onQuery);
  }

  Future<void> loadMore({
    required Future<void> Function(FeatureQuery)? onQuery,
    required bool Function() isAliveAndVisible,
    required VoidCallback onAfterPostFrame,
  }) async {
    if (!isAliveAndVisible() ||
        onQuery == null ||
        requestingMore ||
        _snapshot.status == FeatureLoadStatus.loading) {
      return;
    }
    final next =
        feed.recoveryQuery ??
        feed.begin(_snapshot, _query ?? const FeatureQuery());
    if (next == null) return;
    final generation = feed.generation;
    requestingMoreGeneration = generation;
    moreInterrupted = false;
    _query = next;
    _notify();
    try {
      await onQuery(next);
    } catch (_) {
      if (!_disposed && generation == feed.generation) {
        moreInterrupted ? feed.abandon() : feed.fail();
        if (feed.snapshot != null) _snapshot = feed.snapshot!;
      }
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_disposed || generation != feed.generation) return;
        requestingMoreGeneration = null;
        final interrupted = moreInterrupted;
        moreInterrupted = false;
        if (feed.loading) {
          interrupted ? feed.abandon() : feed.fail();
          if (feed.snapshot != null) _snapshot = feed.snapshot!;
        }
        _notify();
        if (feed.recoveryQuery != null) onAfterPostFrame();
      });
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 单个功能路由页视图：管理自身 [FeatureFeedController]、离屏冻结与失效补读。
class FeatureFeedView extends StatefulWidget {
  const FeatureFeedView({
    super.key,
    required this.snapshot,
    required this.cacheEpoch,
    this.businessCacheEpoch = 0,
    required this.onBack,
    required this.onRetry,
    required this.pageBuilder,
    this.onVisibleSnapshot,
    this.onQuery,
    this.onNavigate,
    this.onQuerySaved,
    this.onControllerChanged,
    this.initialQuery,
    this.forceInitialQuery = false,
    this.restoreDetailAsList = false,
    this.isRootRoute = true,
    this.backLabel = '返回上一层',
    this.isCurrentRoute = true,
    this.staleFromPriorEpoch = false,
    this.onCacheEpochSeen,
  });

  final FeatureSnapshot snapshot;
  final Object cacheEpoch;
  final int businessCacheEpoch;
  final VoidCallback onBack;
  final Future<void> Function() onRetry;
  final Future<void> Function(FeatureQuery)? onQuery;
  final Future<void> Function(FeatureReadNavigation)? onNavigate;
  final void Function(FeatureSnapshot, String)? onVisibleSnapshot;
  final ValueChanged<FeatureQuery>? onQuerySaved;
  final ValueChanged<FeatureFeedController?>? onControllerChanged;
  final Widget Function(FeatureReadPage) pageBuilder;
  final FeatureQuery? initialQuery;
  final bool forceInitialQuery;
  final bool restoreDetailAsList;
  final bool isRootRoute;
  final String backLabel;
  final bool isCurrentRoute;
  final bool staleFromPriorEpoch;
  final ValueChanged<Object>? onCacheEpochSeen;

  @override
  State<FeatureFeedView> createState() => FeatureFeedViewState();
}

class FeatureFeedViewState extends State<FeatureFeedView> {
  late final FeatureFeedController controller;
  bool _tickerEnabled = true;
  bool _wasActive = false;
  bool _reloadScheduled = false;
  bool _updating = false;
  Widget? _cachedOffscreenChild;
  (FeatureSnapshot, String)? _lastReportedVisible;

  static const _invalidatedError = UiError(
    code: UbaaErrorCode.operationConflict,
    title: '列表需要更新',
    message: '请刷新后重试。',
    retryable: true,
  );

  @override
  void initState() {
    super.initState();
    final initial = _initialState();
    controller = FeatureFeedController(
      initialSnapshot: initial.snapshot,
      initialQuery: initial.query,
      onQuerySaved: widget.isRootRoute ? widget.onQuerySaved : null,
    )..addListener(_onControllerUpdated);
    widget.onControllerChanged?.call(controller);
    widget.onCacheEpochSeen?.call(widget.cacheEpoch);
    if (widget.staleFromPriorEpoch) {
      controller.applyEpochInvalidation(
        oldCacheEpoch: Object(),
        newCacheEpoch: widget.cacheEpoch,
        oldBusinessEpoch: widget.businessCacheEpoch,
        newBusinessEpoch: widget.businessCacheEpoch,
        oldRequestRevision: widget.snapshot.readContext?.requestRevision ?? -1,
        visible: false,
      );
    }

    final shouldQueryInitial =
        widget.forceInitialQuery && widget.onQuery != null;
    _wasActive = widget.isCurrentRoute;
    if (shouldQueryInitial) {
      final target = initial.query ?? const FeatureQuery();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.snapshot.feature == initial.snapshot.feature &&
            target.view != FeatureQueryView.cgyyLockCode) {
          unawaited(widget.onQuery!(target));
        }
      });
    } else if (initial.snapshot.status == FeatureLoadStatus.idle &&
        initial.query == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            controller.snapshot.status == FeatureLoadStatus.idle &&
            controller.query == null) {
          unawaited(widget.onRetry());
        }
      });
    } else if (initial.needsListFetch && widget.onQuery != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            controller.snapshot.status == FeatureLoadStatus.idle &&
            controller.query != null) {
          unawaited(
            controller.runQuery(controller.query!, onQuery: widget.onQuery),
          );
        }
      });
    }
  }

  ({FeatureSnapshot snapshot, FeatureQuery? query, bool needsListFetch})
  _initialState() {
    final feature = widget.snapshot.feature;
    if (widget.forceInitialQuery && widget.onQuery != null) {
      return (
        snapshot: FeatureSnapshot(
          feature: feature,
          status: widget.initialQuery?.view == FeatureQueryView.cgyyLockCode
              ? FeatureLoadStatus.idle
              : FeatureLoadStatus.loading,
        ),
        query: widget.initialQuery,
        needsListFetch: false,
      );
    }
    final detailOnly =
        widget.restoreDetailAsList &&
        uiIsDetailOnlySnapshot(
          widget.snapshot,
          widget.snapshot.readContext?.query,
        );
    if (detailOnly) {
      return (
        snapshot: FeatureSnapshot(feature: feature),
        query: const FeatureQuery(),
        needsListFetch: true,
      );
    }
    return (
      snapshot: widget.snapshot,
      query: widget.initialQuery ?? widget.snapshot.readContext?.query,
      needsListFetch: false,
    );
  }

  void _onControllerUpdated() {
    if (_tickerEnabled && widget.isCurrentRoute) {
      _cachedOffscreenChild = null;
    }
    if (!mounted || _updating) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  void _maybeResumeOnActive() {
    final active = _tickerEnabled && widget.isCurrentRoute;
    final becameActive = active && !_wasActive;
    _wasActive = active;
    if (!active) return;
    if (becameActive) {
      _cachedOffscreenChild = null;
      _lastReportedVisible = null;
    }
    _scheduleRecoveryRead();
    _scheduleInvalidatedReload();
    if (becameActive && widget.onQuery != null) {
      final shouldReloadIdle =
          uiIsAssignmentFeature(controller.snapshot.feature) &&
          controller.snapshot.status == FeatureLoadStatus.idle;
      final shouldReloadLoading =
          (controller.snapshot.feature == FeatureId.judge ||
              uiReadableCachedContent(controller.snapshot)) &&
          controller.snapshot.status == FeatureLoadStatus.loading;
      if (shouldReloadIdle || shouldReloadLoading) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_tickerEnabled ||
              !widget.isCurrentRoute ||
              widget.onQuery == null) {
            return;
          }
          unawaited(
            controller.runQuery(
              controller.query ?? const FeatureQuery(),
              onQuery: widget.onQuery,
            ),
          );
        });
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
      if (enabled) {
        _cachedOffscreenChild = null;
        _lastReportedVisible = null;
      }
    }
    _maybeResumeOnActive();
  }

  @override
  void didUpdateWidget(covariant FeatureFeedView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onControllerChanged != widget.onControllerChanged) {
      oldWidget.onControllerChanged?.call(null);
      widget.onControllerChanged?.call(controller);
    }
    _updating = true;
    try {
      if (oldWidget.businessCacheEpoch != widget.businessCacheEpoch) {
        _cachedOffscreenChild = null;
      }
      controller.applyEpochInvalidation(
        oldCacheEpoch: oldWidget.cacheEpoch,
        newCacheEpoch: widget.cacheEpoch,
        oldBusinessEpoch: oldWidget.businessCacheEpoch,
        newBusinessEpoch: widget.businessCacheEpoch,
        oldRequestRevision:
            oldWidget.snapshot.readContext?.requestRevision ?? -1,
        visible: _tickerEnabled && widget.isCurrentRoute,
      );
      if (oldWidget.cacheEpoch != widget.cacheEpoch) {
        widget.onCacheEpochSeen?.call(widget.cacheEpoch);
      }
      final shouldRecover = controller.acceptIncomingSnapshot(
        widget.snapshot,
        sameIdentity: identical(widget.snapshot, oldWidget.snapshot),
        isCurrentRoute: widget.isCurrentRoute,
      );
      if (shouldRecover && _tickerEnabled && widget.isCurrentRoute) {
        _scheduleRecoveryRead();
      }
      _maybeResumeOnActive();
    } finally {
      _updating = false;
    }
  }

  @override
  void dispose() {
    widget.onControllerChanged?.call(null);
    controller.removeListener(_onControllerUpdated);
    controller.dispose();
    super.dispose();
  }

  void _scheduleRecoveryRead() {
    if (controller.feed.recoveryQuery == null) return;
    final generation = controller.feed.generation;
    final query = controller.query;
    final cacheEpoch = widget.cacheEpoch;
    final businessEpoch = widget.businessCacheEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_tickerEnabled ||
          !widget.isCurrentRoute ||
          controller.needsReload ||
          controller.feed.generation != generation ||
          controller.query != query ||
          widget.cacheEpoch != cacheEpoch ||
          widget.businessCacheEpoch != businessEpoch ||
          controller.feed.error != null ||
          controller.snapshot.error != null ||
          controller.requestingMore ||
          controller.feed.loading ||
          controller.feed.recoveryQuery == null) {
        return;
      }
      unawaited(_loadMore());
    });
  }

  void _scheduleInvalidatedReload() {
    if (_reloadScheduled ||
        !controller.needsReload ||
        widget.onQuery == null ||
        !_tickerEnabled ||
        !widget.isCurrentRoute) {
      return;
    }
    _reloadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _reloadScheduled = false;
      if (!mounted ||
          !controller.needsReload ||
          !_tickerEnabled ||
          !widget.isCurrentRoute) {
        return;
      }
      final generation = controller.feed.generation + 1;
      try {
        await controller.runQuery(
          (controller.query ?? const FeatureQuery()).copyWith(
            page: PagedResults.firstPage(controller.snapshot.feature),
          ),
          onQuery: widget.onQuery,
        );
      } catch (_) {
        if (mounted && controller.feed.generation == generation) {
          controller.failRefresh(_invalidatedError);
        }
      }
    });
  }

  Future<void> _loadMore() => controller.loadMore(
    onQuery: widget.onQuery,
    isAliveAndVisible: () => mounted && _tickerEnabled && widget.isCurrentRoute,
    onAfterPostFrame: _scheduleRecoveryRead,
  );

  Future<void> _handleQuery(FeatureQuery query) async {
    final feature = controller.snapshot.feature;
    if (uiIsAssignmentFeature(feature) &&
        !uiIsAssignmentDetailSnapshot(controller.snapshot, controller.query) &&
        const {
          FeatureQueryView.spocDetail,
          FeatureQueryView.judgeDetail,
          FeatureQueryView.judgeBatchDetails,
        }.contains(query.view)) {
      await _handleNavigate(
        FeatureReadNavigation(feature: feature, query: query),
      );
      return;
    }
    await controller.runQuery(query, onQuery: widget.onQuery);
  }

  Future<void> _handleNavigate(FeatureReadNavigation target) async {
    final onNavigate = widget.onNavigate;
    final paginating = controller.feed.loading || controller.requestingMore;
    if (onNavigate == null ||
        target.feature != controller.snapshot.feature ||
        (controller.snapshot.status == FeatureLoadStatus.loading &&
            controller.snapshot.feature != FeatureId.judge &&
            !paginating &&
            !controller.snapshot.refining &&
            !uiReadableCachedContent(controller.snapshot))) {
      return;
    }
    if (paginating) controller.moreInterrupted = true;
    await onNavigate(target);
  }

  @override
  Widget build(BuildContext context) {
    final active = _tickerEnabled && widget.isCurrentRoute;
    if (active) {
      _scheduleInvalidatedReload();
      final visible = controller.visibleSnapshot;
      final title = controller.pageTitle;
      if (!identical(_lastReportedVisible?.$1, visible) ||
          _lastReportedVisible?.$2 != title) {
        _lastReportedVisible = (visible, title);
        final report = widget.onVisibleSnapshot;
        if (report != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted &&
                _tickerEnabled &&
                widget.isCurrentRoute &&
                identical(visible, controller.visibleSnapshot)) {
              report(visible, title);
            }
          });
        }
      }
    } else if (_cachedOffscreenChild case final cached?) {
      return cached;
    }
    final built = widget.pageBuilder(
      FeatureReadPage(
        pageKey: controller.pageKey,
        paging: FeatureDetailPaging(
          generation: controller.paginationGeneration,
          loading: controller.feed.loading || controller.requestingMore,
          error: controller.feed.error,
          hasMore: controller.canLoadMore,
          onLoadMore:
              widget.onQuery == null ||
                  !PagedResults.supports(
                    controller.snapshot.feature,
                    controller.query,
                  )
              ? null
              : _loadMore,
        ),
        scheduleFlowKey: controller.scheduleFlowKey,
        onScheduleTitle: controller.updateScheduleTitle,
        isCurrent: widget.isCurrentRoute,
        snapshot: controller.visibleSnapshot,
        query: controller.query,
        backLabel: widget.backLabel,
        onBack: widget.onBack,
        onRetry: () => controller.query == null || widget.onQuery == null
            ? widget.onRetry()
            : controller.runQuery(
                controller.query!.copyWith(fullRefresh: true),
                onQuery: widget.onQuery,
              ),
        onQuery: widget.onQuery == null ? null : _handleQuery,
        onNavigate: widget.onNavigate == null ? null : _handleNavigate,
        onSwitchView:
            widget.onQuery == null ||
                !widget.isRootRoute ||
                !uiShowsFeatureTabs(
                  controller.snapshot.feature,
                  controller.query,
                )
            ? null
            : (view) => controller.switchView(view, onQuery: widget.onQuery),
      ),
    );
    if (!active) _cachedOffscreenChild = built;
    return built;
  }
}
