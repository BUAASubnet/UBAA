import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../features/schedule/flow.dart' show ScheduleFlowState;
import '../shared/schedule_values.dart' show uiIsWeeklyScheduleQuery;
import 'detail_paging.dart';
import 'feature_detail.dart'
    show FeatureDetailViewState, uiReadableCachedContent;
import 'landing_menu.dart'
    show uiHasLandingMenu, uiReadPageTitle, uiShowsFeatureTabs;
import 'paged_results.dart';

/// 父页只保存展示快照，不回写 AppController 或作为写入核对依据。
class FeatureReadNavigator extends StatefulWidget {
  const FeatureReadNavigator({
    required this.snapshot,
    required this.cacheEpoch,
    this.businessCacheEpoch = 0,
    required this.onExit,
    required this.onRetry,
    required this.pageBuilder,
    required this.onVisibleSnapshot,
    this.onQuery,
    this.onDepthChanged,
    this.initialHomeTarget,
    super.key,
  });

  /// 首次从首页打开时直接显示的目标，避免先渲染一帧列表。
  final FeatureReadNavigation? initialHomeTarget;
  final void Function(FeatureSnapshot, String) onVisibleSnapshot;
  final FeatureSnapshot snapshot;
  final int cacheEpoch;
  final int businessCacheEpoch;
  final VoidCallback onExit;
  final Future<void> Function() onRetry;
  final Future<void> Function(FeatureQuery)? onQuery;

  /// 页面层数变化（进入下一层或返回）时同步通知，外壳据此播放页面过渡。
  final ValueChanged<int>? onDepthChanged;
  final Widget Function(FeatureReadPage) pageBuilder;
  @override
  State<FeatureReadNavigator> createState() => FeatureReadNavigatorState();
}

class FeatureReadNavigatorState extends State<FeatureReadNavigator> {
  final List<_ReadFrame> _frames = [];
  int _nextId = 0;
  int _reportedDepth = 1;
  bool _tickerEnabled = true;
  Widget? _cachedOffscreenChild;
  (FeatureSnapshot, String)? _lastReportedVisible;

  @override
  void setState(VoidCallback fn) {
    _cachedOffscreenChild = null;
    if (_frames.isNotEmpty) _current.cachedChild = null;
    super.setState(fn);
    if (_frames.isNotEmpty) _current.cachedChild = null;
    if (_frames.length != _reportedDepth) {
      _reportedDepth = _frames.length;
      widget.onDepthChanged?.call(_reportedDepth);
    }
  }

  int? _externalAfterRevision;
  bool _reloadScheduled = false;

  /// 从首页直接打开的详情返回时回到首页，而不是功能列表。
  bool _returnToHome = false;
  _ReadFrame? _bykcWriteFrame;
  FeatureQuery? _bykcRefreshQuery;
  FeatureSnapshot? _bykcRefreshSnapshot;

  /// 选退课开始时列表可能正在后台续载下一页：那一页的结果在写入期间不会并入列表，
  /// 记下来以便续载结束时安静地放弃，而不是提示“加载更多失败”。
  void beginBykcCourseWrite() {
    _bykcWriteFrame = _current;
    if (_current.requestingMore || _current.feed.loading) {
      _current.moreInterrupted = true;
    }
  }

  void cancelBykcCourseWrite() {
    _bykcWriteFrame = null;
    _bykcRefreshQuery = null;
    _bykcRefreshSnapshot = null;
  }

  Future<bool> finishBykcCourseWrite({required bool refresh}) async {
    final frame = _bykcWriteFrame;
    try {
      if (!mounted || frame == null || !identical(frame, _current))
        return false;
      if (refresh && widget.onQuery != null) {
        final old = frame.snapshot;
        final paged = PagedResults.supports(old.feature, frame.query);
        final lastPage = old.pagination?.page ?? 1;
        var query = frame.query ?? const FeatureQuery();
        if (paged)
          query = query.copyWith(page: PagedResults.firstPage(old.feature));
        frame.resetFeed(preservePosition: true);
        while (true) {
          _bykcRefreshQuery = query;
          _bykcRefreshSnapshot = null;
          await widget.onQuery!(query);
          // 宿主状态在下一帧传入，等待本次查询结果后再更新可见列表。
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted ||
              !identical(_bykcWriteFrame, frame) ||
              !identical(frame, _current))
            return false;
          final result = _bykcRefreshSnapshot;
          if (result == null ||
              result.error != null ||
              (paged &&
                  result.status == FeatureLoadStatus.success &&
                  result.pagination?.page != query.page) ||
              !const {
                FeatureLoadStatus.success,
                FeatureLoadStatus.empty,
              }.contains(result.status)) {
            setState(() {
              frame.resetFeed(preservePosition: true);
              frame.needsReload = false;
              frame.query = query;
              _externalAfterRevision = null;
              frame.snapshot = old.copyWith(
                status: FeatureLoadStatus.stale,
                details: readonlyFeatureDetails(old.details),
                error: result?.error ?? _invalidatedError,
              );
            });
            await WidgetsBinding.instance.endOfFrame;
            return false;
          }
          final next = frame.feed.accept(result, query);
          final nextQuery = paged && (result.pagination?.page ?? 1) < lastPage
              ? frame.feed.begin(next, query)
              : null;
          if (nextQuery != null) {
            query = nextQuery;
            continue;
          }
          setState(() {
            frame.snapshot = next;
            frame.query = query;
            frame.needsReload = false;
            _externalAfterRevision = null;
            for (final parent in _frames) {
              if (parent.id == frame.bykcChosenParentId) {
                parent.snapshot = next;
                parent.needsReload = false;
              }
            }
          });
          break;
        }
      }
      await WidgetsBinding.instance.endOfFrame;
      return true;
    } on Object catch (error) {
      if (mounted &&
          identical(_bykcWriteFrame, frame) &&
          identical(frame, _current)) {
        setState(() {
          frame!.resetFeed(preservePosition: true);
          frame.needsReload = false;
          frame.query = _bykcRefreshQuery ?? frame.query;
          _externalAfterRevision = null;
          frame.snapshot = frame.snapshot.copyWith(
            status: FeatureLoadStatus.stale,
            details: readonlyFeatureDetails(frame.snapshot.details),
            error: error is UiError ? error : _invalidatedError,
          );
        });
        await WidgetsBinding.instance.endOfFrame;
      }
      return false;
    } finally {
      if (identical(_bykcWriteFrame, frame)) {
        _bykcWriteFrame = null;
        _bykcRefreshQuery = null;
        _bykcRefreshSnapshot = null;
      }
    }
  }

  static const _invalidatedError = UiError(
    code: UbaaErrorCode.operationConflict,
    title: '列表需要更新',
    message: '请刷新后重试。',
    retryable: true,
  );
  _ReadFrame get currentFrame => _current;
  _ReadFrame get _current => _frames.last;
  @override
  void initState() {
    super.initState();
    final target = widget.initialHomeTarget;
    if (target != null &&
        widget.onQuery != null &&
        target.feature == widget.snapshot.feature) {
      _returnToHome = true;
      _frames.add(_homeTargetFrame(target));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(widget.onQuery!(target.query));
      });
      return;
    }
    _frames.add(
      _ReadFrame(
        _nextId++,
        widget.snapshot,
        widget.snapshot.readContext?.query,
        isLanding:
            widget.onQuery != null && uiHasLandingMenu(widget.snapshot.feature),
      ),
    );
    if (widget.snapshot.status == FeatureLoadStatus.idle) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        // 首页待办或成绩提醒可能已在同帧打开指定查询，不能再用默认
        // 读取覆盖它；此时宿主的旧 idle 快照还来不及随重建更新。
        if (mounted &&
            widget.snapshot.status == FeatureLoadStatus.idle &&
            _current.snapshot.status == FeatureLoadStatus.idle &&
            _current.query == null) {
          widget.onRetry();
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled != _tickerEnabled) {
      _tickerEnabled = enabled;
      _cachedOffscreenChild = null;
      if (enabled) {
        _lastReportedVisible = null;
        if (_frames.isNotEmpty) _current.cachedChild = null;
      }
    }
    if (_tickerEnabled) {
      _scheduleRecoveryRead(_current);
    }
  }

  void _applyEpochInvalidation(FeatureReadNavigator oldWidget) {
    if (oldWidget.businessCacheEpoch != widget.businessCacheEpoch) {
      _bykcWriteFrame = null;
      _cachedOffscreenChild = null;
      // 清理内容但保留返回路径、查询参数和当前页面key。
      for (final frame in _frames) {
        frame.bykcCatalog = null;
        frame.cachedChild = null;
        frame.resetFeed();
        frame.needsReload = false;
        frame.snapshot = FeatureSnapshot(
          feature: frame.snapshot.feature,
          readContext: frame.snapshot.readContext,
        );
      }
      _externalAfterRevision = null;
    }
    if (oldWidget.cacheEpoch != widget.cacheEpoch) {
      for (final frame in _frames) {
        frame.bykcCatalog = null;
        if (identical(frame, _bykcWriteFrame)) continue;
        if (frame.snapshot.feature == FeatureId.schedule &&
            uiIsWeeklyScheduleQuery(frame.query) &&
            frame.snapshot.evidence?.complete == true) {
          continue;
        }
        frame.feed.cancelPending();
        frame.cachedChild = null;
        frame.snapshot = frame.snapshot.copyWith(
          status:
              frame.snapshot.details.isNotEmpty ||
                  frame.snapshot.overview != null
              ? FeatureLoadStatus.stale
              : frame.snapshot.status,
          details: readonlyFeatureDetails(frame.snapshot.details),
          overview: readonlyFeatureOverview(frame.snapshot.overview),
        );
        // 当前查询由 App 接续；返回旧父页时重新核对，保留导航和已显示内容。
        if (!frame.isLanding &&
            (!identical(frame, _current) || !_tickerEnabled))
          frame.needsReload = true;
      }
      _externalAfterRevision =
          oldWidget.snapshot.readContext?.requestRevision ?? -1;
    }
  }

  @override
  void didUpdateWidget(covariant FeatureReadNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    final incoming = widget.snapshot;
    final context = incoming.readContext;
    _applyEpochInvalidation(oldWidget);
    if (_current.isLanding) {
      if (_externalAfterRevision == null ||
          (context?.requestRevision ?? -1) > _externalAfterRevision!) {
        _current.snapshot = incoming;
        _current.cachedChild = null;
      }
      return;
    }
    // 固定路线回读及中间失效只影响业务快照。当前展示等最终刷新后整体替换。
    if (identical(_bykcWriteFrame, _current)) {
      if (_bykcRefreshQuery != null &&
          context?.hasSameQuery(_bykcRefreshQuery) == true &&
          incoming.status != FeatureLoadStatus.loading) {
        _bykcRefreshSnapshot = incoming;
      }
      return;
    }
    if ((_current.bykcChosenKey != null ||
            PagedResults.supports(incoming.feature, _current.query)) &&
        _externalAfterRevision != null &&
        (context?.requestRevision ?? -1) <= _externalAfterRevision!)
      return;
    if (context != null &&
        _externalAfterRevision != null &&
        context.requestRevision > _externalAfterRevision!) {
      _externalAfterRevision = null;
      if (!context.hasSameQuery(_current.query)) {
        _frames[_frames.length - 1] = _ReadFrame(
          _nextId++,
          incoming,
          context.query,
        );
        if (_tickerEnabled) _cachedOffscreenChild = null;
        return;
      }
    }
    final isChosenParentRead =
        _current.bykcChosenKey != null &&
        context?.query?.view == FeatureQueryView.bykcChosenCourses &&
        context?.query?.courseId == null;
    if (!identical(incoming, oldWidget.snapshot) &&
        (context == null ||
            context.hasSameQuery(_current.query) ||
            isChosenParentRead)) {
      _current.needsReload = false;
      _current.cachedChild = null;
      _current.snapshot =
          incoming.feature == FeatureId.bykc &&
              context?.query?.view == FeatureQueryView.bykcDetail &&
              incoming.status == FeatureLoadStatus.stale
          ? incoming.copyWith(details: readonlyFeatureDetails(incoming.details))
          : _current.feed.accept(incoming, _current.query);
      if (incoming.status != FeatureLoadStatus.loading) {
        _scheduleRecoveryRead(_current);
      }
      if (_current.bykcChosenKey != null &&
          context != null &&
          incoming.status != FeatureLoadStatus.loading) {
        // 组合详情中的已选读取仍更新具体父帧，返回时不能复活旧记录。
        for (final frame in _frames) {
          if (!identical(frame, _current) &&
              (context.hasSameQuery(frame.query) ||
                  frame.id == _current.bykcChosenParentId)) {
            frame.snapshot = incoming;
            frame.cachedChild = null;
          }
        }
      }
    }
  }

  bool get _isAssignmentFeature =>
      widget.snapshot.feature == FeatureId.spoc ||
      widget.snapshot.feature == FeatureId.judge;

  bool _isAssignmentDetail(_ReadFrame frame) =>
      _isAssignmentFeature &&
      (const {
            FeatureQueryView.spocDetail,
            FeatureQueryView.judgeDetail,
            FeatureQueryView.judgeBatchDetails,
          }.contains(frame.query?.view) ||
          frame.snapshot.details.any(
            (detail) => switch (detail.presentation) {
              SpocAssignmentPresentation p => p.isDetail,
              JudgeAssignmentPresentation p => p.isDetail,
              _ => false,
            },
          ));

  _ReadFrame _assignmentList() {
    if (!_isAssignmentDetail(_frames.first)) return _frames.first;
    return _ReadFrame(
      _nextId++,
      FeatureSnapshot(feature: widget.snapshot.feature),
      const FeatureQuery(),
    );
  }

  /// 功能入口回到子菜单或作业列表，具体待办仍沿指定查询打开。
  void openList() {
    if (widget.onQuery == null) return;
    _returnToHome = false;
    if (uiHasLandingMenu(widget.snapshot.feature)) {
      if (_current.isLanding) return;
      final landing = _frames.first.isLanding
          ? _frames.first
          : _ReadFrame(_nextId++, widget.snapshot, null, isLanding: true);
      setState(() {
        _frames
          ..clear()
          ..add(landing);
      });
      return;
    }
    if (!_isAssignmentFeature &&
        _frames.first.query?.view != FeatureQueryView.bykcDetail) {
      return;
    }
    // 首页直达的博雅课程详情没有父列表，功能入口要换成选课第一页。
    final parent = _isAssignmentFeature
        ? _assignmentList()
        : _ReadFrame(
            _nextId++,
            FeatureSnapshot(feature: widget.snapshot.feature),
            const FeatureQuery(),
          );
    setState(() {
      _externalAfterRevision = null;
      _frames
        ..clear()
        ..add(parent);
    });
    if (parent.snapshot.status == FeatureLoadStatus.idle) {
      unawaited(_query(parent, parent.query ?? const FeatureQuery()));
    }
  }

  Future<void> openFromHome(FeatureReadNavigation target) async {
    if (widget.onQuery == null || target.feature != widget.snapshot.feature)
      return;
    // 只放目标这一层：直接显示详情，返回时回到首页。
    setState(() {
      _externalAfterRevision = null;
      _returnToHome = true;
      _frames
        ..clear()
        ..add(_homeTargetFrame(target));
    });
    await widget.onQuery!(target.query);
  }

  _ReadFrame _homeTargetFrame(FeatureReadNavigation target) => _ReadFrame(
    _nextId++,
    FeatureSnapshot(feature: target.feature, status: FeatureLoadStatus.loading),
    target.query,
  );

  void selectScheduleTerm() =>
      _current.scheduleFlowKey.currentState?.selectTerm();

  void goBack() {
    if (_frames.length == 1) {
      if (_returnToHome) {
        _returnToHome = false;
        widget.onExit();
        return;
      }
      if (_isAssignmentDetail(_current) && widget.onQuery != null) {
        openList();
        return;
      }
      widget.onExit();
    } else {
      setState(() => _frames.removeLast());
      if (_isAssignmentFeature &&
          _current.snapshot.status == FeatureLoadStatus.idle &&
          widget.onQuery != null) {
        unawaited(_query(_current, _current.query ?? const FeatureQuery()));
      } else if ((widget.snapshot.feature == FeatureId.judge ||
              uiReadableCachedContent(_current.snapshot)) &&
          _current.snapshot.status == FeatureLoadStatus.loading &&
          widget.onQuery != null) {
        unawaited(_query(_current, _current.query ?? const FeatureQuery()));
      }
    }
  }

  Future<void> refreshCurrent() {
    if (_bykcWriteFrame != null) return Future.value();
    final detailsRefresh = _current.pageKey.currentState?.refreshDetails();
    if (detailsRefresh != null) return detailsRefresh;
    if (!_current.isLanding &&
        widget.onQuery != null &&
        PagedResults.supports(widget.snapshot.feature, _current.query)) {
      return _query(
        _current,
        (_current.query ?? const FeatureQuery()).copyWith(
          page: PagedResults.firstPage(widget.snapshot.feature),
        ),
      );
    }
    return _current.isLanding ||
            _current.query == null ||
            widget.onQuery == null
        ? widget.onRetry()
        : _query(_current, _current.query!);
  }

  Future<void> _query(_ReadFrame frame, FeatureQuery query) async {
    if (widget.onQuery == null ||
        !identical(frame, _current) ||
        identical(frame, _bykcWriteFrame))
      return;
    if (_isAssignmentFeature &&
        !_isAssignmentDetail(frame) &&
        const {
          FeatureQueryView.spocDetail,
          FeatureQueryView.judgeDetail,
          FeatureQueryView.judgeBatchDetails,
        }.contains(query.view)) {
      await _navigate(
        FeatureReadNavigation(feature: widget.snapshot.feature, query: query),
      );
      return;
    }
    if (frame.isLanding) {
      await _navigate(
        FeatureReadNavigation(feature: widget.snapshot.feature, query: query),
        force: true,
      );
      return;
    }
    setState(() {
      _externalAfterRevision = null;
      frame.bykcCatalog = null;
      final previousQuery = frame.query ?? const FeatureQuery();
      final refreshCatalog =
          frame.snapshot.feature == FeatureId.bykc &&
          query.view == FeatureQueryView.summary &&
          query.page == PagedResults.firstPage(FeatureId.bykc) &&
          query
              .copyWith(page: 0, fullRefresh: false)
              .hasSameParameters(
                previousQuery.copyWith(page: 0, fullRefresh: false),
              ) &&
          frame.snapshot.details.isNotEmpty;
      if (refreshCatalog) {
        if (frame.feed.snapshot == null) {
          frame.feed.accept(frame.snapshot, previousQuery);
        }
        frame.feed.cancelPending();
        frame.snapshot = frame.feed.snapshot!;
      } else {
        final switchingScheduleWeek =
            frame.snapshot.feature == FeatureId.schedule &&
            uiIsWeeklyScheduleQuery(previousQuery) &&
            uiIsWeeklyScheduleQuery(query);
        frame.resetFeed(preservePosition: switchingScheduleWeek);
      }
      frame.needsReload = false;
      if (frame.query == null || !query.hasSameParameters(frame.query!))
        frame.bykcChosenKey = null;
      if (frame.query == null || !query.hasSameParameters(frame.query!))
        frame.scheduleTitle = null;
      frame.query = query;
    });
    await widget.onQuery!(query);
  }

  bool _canLoadMore(_ReadFrame frame) {
    if (frame.feed.snapshot != null) return frame.feed.hasMore;
    final snapshot = frame.snapshot;
    final page = snapshot.pagination;
    return snapshot.status == FeatureLoadStatus.success &&
        snapshot.evidence?.complete != false &&
        snapshot.evidence?.origin != DataOrigin.persisted &&
        page != null &&
        (page.hasMore ?? (page.page < page.effectiveTotalPages));
  }

  /// 只继续复核已经显示过的分页范围；新页由列表按需请求。
  void _scheduleRecoveryRead(_ReadFrame frame) {
    if (frame.feed.recoveryQuery == null) return;
    final generation = frame.feed.generation;
    final query = frame.query;
    final cacheEpoch = widget.cacheEpoch;
    final businessEpoch = widget.businessCacheEpoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(frame, _current) ||
          frame.isLanding ||
          frame.needsReload ||
          frame.feed.generation != generation ||
          frame.query != query ||
          widget.cacheEpoch != cacheEpoch ||
          widget.businessCacheEpoch != businessEpoch ||
          frame.feed.error != null ||
          frame.snapshot.error != null ||
          frame.requestingMore ||
          frame.feed.loading ||
          frame.feed.recoveryQuery == null)
        return;
      unawaited(_loadMore(frame));
    });
  }

  Future<void> _loadMore(_ReadFrame frame) async {
    if (!mounted ||
        widget.onQuery == null ||
        !identical(frame, _current) ||
        identical(frame, _bykcWriteFrame) ||
        frame.requestingMore ||
        frame.snapshot.status == FeatureLoadStatus.loading ||
        !TickerMode.valuesOf(context).enabled)
      return;
    final next =
        frame.feed.recoveryQuery ??
        frame.feed.begin(frame.snapshot, frame.query ?? const FeatureQuery());
    if (next == null) return;
    final generation = frame.feed.generation;
    setState(() {
      frame._requestingMoreGeneration = generation;
      frame.moreInterrupted = false;
      frame.query = next;
    });
    try {
      await widget.onQuery!(next);
    } catch (_) {
      if (mounted && generation == frame.feed.generation) {
        frame.moreInterrupted ? frame.feed.abandon() : frame.feed.fail();
        if (frame.feed.snapshot != null) frame.snapshot = frame.feed.snapshot!;
      }
    } finally {
      // 宿主状态通知在下一帧传入，不能把尚未构建的成功响应当成失败。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || generation != frame.feed.generation) return;
        setState(() {
          frame._requestingMoreGeneration = null;
          final interrupted = frame.moreInterrupted;
          frame.moreInterrupted = false;
          if (frame.feed.loading) {
            // 被选退课打断的续载不算失败；列表回到续载前的内容。
            interrupted ? frame.feed.abandon() : frame.feed.fail();
            if (frame.feed.snapshot != null)
              frame.snapshot = frame.feed.snapshot!;
          }
        });
        if (frame.feed.recoveryQuery != null) _scheduleRecoveryRead(frame);
      });
      if (mounted) setState(() {});
    }
  }

  Future<void> _navigate(
    FeatureReadNavigation target, {
    bool force = false,
  }) async {
    if (widget.onQuery == null ||
        target.feature != widget.snapshot.feature ||
        (_current.snapshot.status == FeatureLoadStatus.loading &&
            !_current.isLanding &&
            widget.snapshot.feature != FeatureId.judge &&
            !uiReadableCachedContent(_current.snapshot)))
      return;
    final cached = _current.snapshot;
    final reuseDefault =
        !force &&
        _current.isLanding &&
        target.query.hasSameParameters(const FeatureQuery()) &&
        (cached.readContext?.query == null ||
            cached.readContext!.query!.hasSameParameters(target.query)) &&
        cached.status != FeatureLoadStatus.idle;
    if (reuseDefault) {
      setState(() {
        _externalAfterRevision = null;
        _frames.add(
          _ReadFrame(
            _nextId++,
            cached,
            cached.readContext?.query,
            navigationQuery: target.query,
          ),
        );
      });
      return;
    }
    final frame = _ReadFrame(
      _nextId++,
      FeatureSnapshot(
        feature: target.feature,
        status: target.query.view == FeatureQueryView.cgyyLockCode
            ? FeatureLoadStatus.idle
            : FeatureLoadStatus.loading,
      ),
      target.query,
      bykcCatalog:
          target.feature == FeatureId.bykc &&
              target.query.view == FeatureQueryView.bykcDetail &&
              (_current.query?.view ?? FeatureQueryView.summary) ==
                  FeatureQueryView.summary
          ? cached
          : null,
    );
    setState(() {
      _externalAfterRevision = null;
      _frames.add(frame);
    });
    await widget.onQuery!(target.query);
  }

  Future<void> _openBykcChosen(FeatureDetail detail) async {
    if (widget.snapshot.feature != FeatureId.bykc ||
        _current.snapshot.status == FeatureLoadStatus.loading ||
        !_current.snapshot.details.any((d) => identical(d, detail)))
      return;
    final value = detail.presentation;
    if (value is! BykcChosenPresentation ||
        value.courseId <= 0 ||
        widget.onQuery == null)
      return;
    final parent = _current;
    final query = FeatureQuery(
      view: FeatureQueryView.bykcChosenCourses,
      courseId: '${value.courseId}',
    );
    setState(
      () => _frames.add(
        _ReadFrame(
          _nextId++,
          parent.snapshot.copyWith(
            status: FeatureLoadStatus.loading,
            clearDetails: true,
          ),
          query,
          bykcChosenKey: (value.recordId, value.courseId),
          bykcChosenParentId: parent.id,
        ),
      ),
    );
    await widget.onQuery!(query);
  }

  void _scheduleInvalidatedReload() {
    final frame = _current;
    if (identical(_bykcWriteFrame, frame) ||
        _reloadScheduled ||
        !frame.needsReload ||
        frame.isLanding ||
        widget.onQuery == null ||
        !TickerMode.valuesOf(context).enabled)
      return;
    _reloadScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _reloadScheduled = false;
      if (!mounted ||
          !identical(frame, _current) ||
          !frame.needsReload ||
          !TickerMode.valuesOf(context).enabled)
        return;
      final generation = frame.feed.generation + 1;
      try {
        await _query(
          frame,
          (frame.query ?? const FeatureQuery()).copyWith(
            page: PagedResults.firstPage(frame.snapshot.feature),
          ),
        );
      } catch (_) {
        if (mounted &&
            identical(frame, _current) &&
            frame.feed.generation == generation) {
          setState(
            () => frame.snapshot = FeatureSnapshot(
              feature: frame.snapshot.feature,
              status: FeatureLoadStatus.failure,
              error: _invalidatedError,
            ),
          );
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_tickerEnabled) {
      _scheduleInvalidatedReload();
      final visible = _current.visibleSnapshot;
      final title = _current.bykcChosenKey != null
          ? '课程详情'
          : visible.feature == FeatureId.schedule
          ? '课表'
          : _current.scheduleTitle ??
                uiReadPageTitle(
                  visible.feature,
                  _current.query ?? _current.navigationQuery,
                  _current.isLanding,
                );
      if (!identical(_lastReportedVisible?.$1, visible) ||
          _lastReportedVisible?.$2 != title) {
        _lastReportedVisible = (visible, title);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _tickerEnabled &&
              identical(visible, _current.visibleSnapshot)) {
            widget.onVisibleSnapshot(visible, title);
          }
        });
      }
    } else if (_cachedOffscreenChild case final cached?) {
      return cached;
    }
    final stack = IndexedStack(
      index: _frames.length - 1,
      children: [
        for (final frame in _frames)
          ExcludeFocus(
            key: ValueKey<int>(frame.id),
            excluding: !identical(frame, _current),
            child: TickerMode(
              enabled: identical(frame, _current),
              child: identical(frame, _current)
                  ? _buildFramePage(frame)
                  : (frame.cachedChild ??= _buildFramePage(frame)),
            ),
          ),
      ],
    );
    if (!_tickerEnabled) {
      _cachedOffscreenChild = stack;
    }
    return stack;
  }

  Widget _buildFramePage(_ReadFrame frame) => widget.pageBuilder(
    FeatureReadPage(
      pageKey: frame.pageKey,
      paging: FeatureDetailPaging(
        generation: frame.paginationGeneration,
        loading: frame.feed.loading || frame.requestingMore,
        error: frame.feed.error,
        hasMore: _canLoadMore(frame),
        onLoadMore:
            widget.onQuery == null ||
                !PagedResults.supports(frame.snapshot.feature, frame.query)
            ? null
            : () => _loadMore(frame),
      ),
      scheduleFlowKey: frame.scheduleFlowKey,
      onScheduleTitle: (title) {
        if (!mounted ||
            !identical(frame, _current) ||
            frame.scheduleTitle == title)
          return;
        setState(() => frame.scheduleTitle = title);
      },
      isLanding: frame.isLanding,
      isCurrent: identical(frame, _current),
      snapshot: frame.bykcChosenKey == null
          ? frame.snapshot
          : frame.visibleSnapshot,
      bykc: (
        chosenDetail: frame.bykcChosenKey != null,
        listCourse: frame.bykcListCourse,
        openChosen: _openBykcChosen,
      ),
      query: frame.query,
      backLabel: _frames.indexOf(frame) == 0 ? '返回功能列表' : '返回上一层',
      onBack: goBack,
      onRetry: () => frame.query == null || widget.onQuery == null
          ? widget.onRetry()
          : _query(frame, frame.query!),
      onQuery: widget.onQuery == null ? null : (query) => _query(frame, query),
      onNavigate: widget.onQuery == null ? null : _navigate,
      onSwitchView:
          widget.onQuery == null ||
              _frames.indexOf(frame) != 0 ||
              frame.bykcChosenKey != null ||
              !uiShowsFeatureTabs(
                frame.snapshot.feature,
                frame.query ?? frame.navigationQuery,
              )
          ? null
          : (view) => openFromHome(
              FeatureReadNavigation(
                feature: frame.snapshot.feature,
                query: FeatureQuery(view: view),
              ),
            ),
    ),
  );
}

class _ReadFrame {
  _ReadFrame(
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

  int? _requestingMoreGeneration;
  bool get requestingMore => _requestingMoreGeneration == feed.generation;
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
