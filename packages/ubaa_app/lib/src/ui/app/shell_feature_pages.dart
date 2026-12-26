part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
  bool _isTypedFeature(FeatureId feature) =>
      feature == FeatureId.schedule ||
      feature == FeatureId.classroom ||
      feature == FeatureId.evaluation ||
      feature == FeatureId.libbook ||
      feature == FeatureId.ygdk ||
      feature == FeatureId.signin ||
      feature == FeatureId.cgyy ||
      feature == FeatureId.hangzhouCgyy ||
      feature == FeatureId.bykc ||
      feature == FeatureId.exam ||
      feature == FeatureId.grades ||
      feature == FeatureId.spoc ||
      feature == FeatureId.judge;

  FeatureFeedController? _currentFeatureController(FeatureId feature) {
    for (var i = _featureControllers.length - 1; i >= 0; i--) {
      if (_featureControllers[i].$1 == feature) {
        return _featureControllers[i].$2;
      }
    }
    return null;
  }

  void _registerFeatureController(
    FeatureId feature,
    FeatureFeedController? controller,
  ) {
    if (controller == null) return;
    _featureControllers.add((feature, controller));
  }

  void _unregisterFeatureController(
    FeatureId feature,
    FeatureFeedController? controller,
  ) {
    if (controller == null) return;
    _featureControllers.removeWhere(
      (entry) => entry.$1 == feature && identical(entry.$2, controller),
    );
  }

  void _pushFeatureRoute(
    FeatureId feature, {
    FeatureQuery? initialQuery,
    required bool forceInitialQuery,
    required bool restoreDetailAsList,
    required bool isRootRoute,
    required bool fromHome,
    required bool recordVisit,
    bool replaceTopFeature = false,
    BykcCourseCatalogItem? bykcPreviewItem,
    int? bykcChosenRecordId,
  }) {
    if (_wideAbout) _updateShell(() => _wideAbout = false);
    _navigationGeneration++;
    _widgetAgendaDate = null;
    if (recordVisit) {
      _host.onFeatureOpened?.call(feature.wireName);
      _recordFeatureVisit(feature);
    }
    final tab = _activeTab;
    final observer = _tabObservers[tab]!;
    _runOnTabNavigator(tab, (navigator) {
      final routeId = _nextRouteId++;
      final visiblePage = ValueNotifier<(FeatureSnapshot, String)?>(null);
      late final PageRoute<void> route;
      route = shellRoute<void>(
        context: navigator.context,
        settings: RouteSettings(
          name: 'feature:${feature.name}:$routeId',
          arguments: FeatureRouteInfo(feature, fromHome: fromHome),
        ),
        builder: (routeContext) => _isTypedFeature(feature)
            ? _TypedFeatureRouteHost(
                shell: this,
                route: route,
                observer: observer,
                feature: feature,
                initialQuery: initialQuery,
                isRootRoute: isRootRoute,
                bykcPreviewItem: bykcPreviewItem,
                bykcChosenRecordId: bykcChosenRecordId,
              )
            : _FeatureRouteHost(
                shell: this,
                route: route,
                observer: observer,
                feature: feature,
                visiblePage: visiblePage,
                initialQuery: initialQuery,
                forceInitialQuery: forceInitialQuery,
                restoreDetailAsList: restoreDetailAsList,
                isRootRoute: isRootRoute,
              ),
      );
      if (replaceTopFeature && observer.topInfo is FeatureRouteInfo) {
        final stale = observer.currentRoute;
        if (stale != null && !stale.isFirst) navigator.removeRoute(stale);
      }
      final future = navigator.push(route);
      unawaited(future.whenComplete(visiblePage.dispose));
    });
  }

  Widget _buildFeaturePageBody(FeatureId feature, FeatureReadPage page) =>
      const SizedBox.shrink();
}

class _FeatureRouteHost extends StatefulWidget {
  const _FeatureRouteHost({
    required this.shell,
    required this.route,
    required this.observer,
    required this.feature,
    required this.visiblePage,
    required this.initialQuery,
    required this.forceInitialQuery,
    required this.restoreDetailAsList,
    required this.isRootRoute,
  });

  final _UbaaMainShellState shell;
  final Route<dynamic> route;
  final TabRouteObserver observer;
  final FeatureId feature;
  final ValueNotifier<(FeatureSnapshot, String)?> visiblePage;
  final FeatureQuery? initialQuery;
  final bool forceInitialQuery;
  final bool restoreDetailAsList;
  final bool isRootRoute;

  @override
  State<_FeatureRouteHost> createState() => _FeatureRouteHostState();
}

class _FeatureRouteHostState extends State<_FeatureRouteHost> {
  FeatureFeedController? _controller;

  void _onControllerChanged(FeatureFeedController? next) {
    if (next == null) {
      widget.shell._unregisterFeatureController(widget.feature, _controller);
      _controller = null;
      return;
    }
    if (identical(_controller, next)) return;
    widget.shell._unregisterFeatureController(widget.feature, _controller);
    _controller = next;
    widget.shell._registerFeatureController(widget.feature, next);
  }

  void _handleBack() {
    if (widget.shell._writeBusy) return;
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    _ShellEnvScope.depend(context);
    final shell = widget.shell;
    final feature = widget.feature;
    final memory = shell._featureMemory.of(feature);
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final host = shell._host;
    final currentCacheEpoch = (
      host.readCacheEpoch,
      host.featureMutations[feature],
    );
    final staleFromPriorEpoch =
        widget.isRootRoute &&
        memory.lastCacheEpoch != null &&
        memory.lastCacheEpoch != currentCacheEpoch &&
        memory.activeQuery != null;
    Widget buildFeed(FeatureSnapshot snapshot, bool isCurrentRoute) =>
        FeatureFeedView(
          snapshot: snapshot,
          cacheEpoch: currentCacheEpoch,
          businessCacheEpoch: shell._contentEpoch,
          initialQuery: widget.initialQuery,
          forceInitialQuery: widget.forceInitialQuery,
          restoreDetailAsList: widget.restoreDetailAsList,
          isRootRoute: widget.isRootRoute,
          backLabel: widget.isRootRoute ? '返回功能列表' : '返回上一层',
          isCurrentRoute: isCurrentRoute,
          staleFromPriorEpoch: staleFromPriorEpoch,
          onCacheEpochSeen: widget.isRootRoute
              ? (epoch) => memory.lastCacheEpoch = epoch
              : null,
          onControllerChanged: _onControllerChanged,
          onQuerySaved: widget.isRootRoute
              ? (query) => memory.activeQuery = query
              : null,
          onVisibleSnapshot: (snap, title) {
            if (widget.visiblePage.value != (snap, title)) {
              widget.visiblePage.value = (snap, title);
            }
          },
          onBack: _handleBack,
          onRetry: () => shell._joinRefresh((
            feature,
            'retry',
          ), () => host.retryFeature(feature)),
          onQuery: host.queryFeature == null
              ? null
              : (query) => host.queryFeature!(feature, query),
          onNavigate: host.queryFeature == null
              ? null
              : (target) async {
                  shell._pushFeatureRoute(
                    target.feature,
                    initialQuery: target.query,
                    forceInitialQuery: true,
                    restoreDetailAsList: false,
                    isRootRoute: false,
                    fromHome: false,
                    recordVisit: false,
                  );
                },
          pageBuilder: (page) => PullToRefresh(
            onRefresh: () => shell._pull(
              () => shell._refreshFeature(
                feature,
                _controller,
                currentQueryOnly: true,
              ),
            ),
            enabled: page.isCurrent && !shell._writeBusy,
            child: shell._courseEntries(
              page.query?.term,
              shell._buildFeaturePageBody(feature, page),
            ),
          ),
        );
    final listenable = host.snapshotListenables[feature];
    return ValueListenableBuilder<Route<dynamic>?>(
      valueListenable: widget.observer.topRoute,
      builder: (context, topRoute, _) {
        final isCurrentRoute = identical(topRoute, widget.route);
        final feedBody = listenable != null
            ? ValueListenableBuilder<FeatureSnapshot>(
                valueListenable: listenable,
                builder: (_, snapshot, _) =>
                    buildFeed(snapshot, isCurrentRoute),
              )
            : buildFeed(host.snapshots[feature]!, isCurrentRoute);
        return PopScope<void>(
          canPop: !shell._writeBusy,
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: uiShellPane(
              maxWidth: UbaaTheme.pageMaxWidth,
              wide: wide,
              header: shell
                  ._buildHeaderSpec(
                    touchRefresh: touchRefresh,
                    visiblePage: widget.visiblePage,
                    goBack: _handleBack,
                    selectTerm: () => _controller?.selectScheduleTerm(),
                  )
                  .build(
                    context,
                    wide: wide,
                    atRoot: false,
                    feature: feature,
                    rootTitle: '',
                    refreshAction: () =>
                        shell._refreshFeature(feature, _controller),
                    backTooltip: isCurrentRoute,
                  ),
              body: widget.isRootRoute
                  ? PageStorage(
                      bucket: memory.storage,
                      child: FeatureSearchMemoryScope(
                        initialText: memory.searchText,
                        onChanged: (text) => memory.searchText = text,
                        child: feedBody,
                      ),
                    )
                  : feedBody,
            ),
          ),
        );
      },
    );
  }
}

/// 面向已迁移类型化功能页（`classroom`、`evaluation`、`libbook`、`ygdk`、`signin`、`cgyy`、`hangzhouCgyy`、`bykc`）的轻量路由宿主。
class _TypedFeatureRouteHost extends StatefulWidget {
  const _TypedFeatureRouteHost({
    required this.shell,
    required this.route,
    required this.observer,
    required this.feature,
    required this.initialQuery,
    required this.isRootRoute,
    this.bykcPreviewItem,
    this.bykcChosenRecordId,
  });

  final _UbaaMainShellState shell;
  final Route<dynamic> route;
  final TabRouteObserver observer;
  final FeatureId feature;
  final FeatureQuery? initialQuery;
  final bool isRootRoute;
  final BykcCourseCatalogItem? bykcPreviewItem;
  final int? bykcChosenRecordId;

  @override
  State<_TypedFeatureRouteHost> createState() => _TypedFeatureRouteHostState();
}

class _TypedFeatureRouteHostState extends State<_TypedFeatureRouteHost> {
  final ValueNotifier<ResourceSlot<dynamic>?> _syncSlot =
      ValueNotifier<ResourceSlot<dynamic>?>(null);
  ResourceStore? _fallbackStore;
  Future<void> Function()? _refreshAction;
  VoidCallback? _selectTermAction;
  bool _disposed = false;

  void _registerSelectTerm(VoidCallback? action) {
    _selectTermAction = action;
  }

  ResourceStore get _store =>
      widget.shell._host.store ?? (_fallbackStore ??= ResourceStore());

  void _handleBack() {
    if (widget.shell._writeBusy) return;
    Navigator.of(context).maybePop();
  }

  void _registerRefresh(Future<void> Function()? action) {
    final previous = _refreshAction;
    _refreshAction = action;
    if (action == null) {
      if (previous != null &&
          identical(
            widget.shell._typedFeatureRefreshes[widget.feature],
            previous,
          )) {
        widget.shell._typedFeatureRefreshes.remove(widget.feature);
      }
    } else {
      widget.shell._typedFeatureRefreshes[widget.feature] = action;
    }
  }

  void _setSyncSlot(ResourceSlot<dynamic>? slot) {
    if (_disposed || identical(_syncSlot.value, slot)) return;
    final phase = WidgetsBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      _syncSlot.value = slot;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && !identical(_syncSlot.value, slot)) {
          _syncSlot.value = slot;
        }
      });
    }
  }

  bool get _isCgyyLockCode =>
      widget.feature == FeatureId.cgyy &&
      widget.initialQuery?.view == FeatureQueryView.cgyyLockCode;

  bool get _isCgyyOrderDetail =>
      widget.feature == FeatureId.cgyy &&
      widget.initialQuery?.view == FeatureQueryView.cgyyOrderDetail &&
      widget.initialQuery?.orderId != null;

  bool get _isBykcCourseDetail =>
      widget.feature == FeatureId.bykc &&
      widget.initialQuery?.view == FeatureQueryView.bykcDetail &&
      widget.initialQuery?.courseId != null;

  bool get _isBykcChosenDetail =>
      widget.feature == FeatureId.bykc &&
      widget.initialQuery?.view == FeatureQueryView.bykcChosenCourses &&
      widget.initialQuery?.courseId != null;

  bool get _isBykcProfile =>
      widget.feature == FeatureId.bykc &&
      widget.initialQuery?.view == FeatureQueryView.bykcProfile;

  bool get _isSpocDetail =>
      widget.feature == FeatureId.spoc &&
      widget.initialQuery?.view == FeatureQueryView.spocDetail &&
      widget.initialQuery?.assignmentId != null;

  bool get _isJudgeDetail =>
      widget.feature == FeatureId.judge &&
      widget.initialQuery?.view == FeatureQueryView.judgeDetail &&
      widget.initialQuery?.courseId != null &&
      widget.initialQuery?.assignmentId != null;

  String? get _titleOverride {
    if (_isCgyyLockCode) return '查看密码';
    if (_isCgyyOrderDetail) return '预约详情';
    if (_isBykcCourseDetail || _isBykcChosenDetail) return '课程详情';
    if (_isBykcProfile) return '博雅资料';
    if (_isSpocDetail || _isJudgeDetail) return '作业详情';
    return null;
  }

  Future<void> _triggerRefresh() {
    if (_isCgyyLockCode) {
      widget.shell._refreshLockDisplay();
      return Future<void>.value();
    }
    final action = _refreshAction;
    if (action != null) {
      return widget.shell._joinRefresh(widget.feature, action);
    }
    return widget.shell._joinRefresh(
      widget.feature,
      () => widget.shell._host.retryFeature(widget.feature),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    if (_refreshAction != null &&
        identical(
          widget.shell._typedFeatureRefreshes[widget.feature],
          _refreshAction,
        )) {
      widget.shell._typedFeatureRefreshes.remove(widget.feature);
    }
    _syncSlot.dispose();
    _fallbackStore?.dispose();
    super.dispose();
  }

  Widget _buildTypedSyncStatus(
    BuildContext context,
    Future<void> Function()? refresh,
  ) {
    final refreshTooltip =
        widget.feature == FeatureId.schedule &&
            widget.shell._host.saveScheduleImport != null
        ? '刷新'
        : '刷新当前查询';
    return ValueListenableBuilder<ResourceSlot<dynamic>?>(
      valueListenable: _syncSlot,
      builder: (context, slot, _) {
        if (slot == null || slot.isDisposed) {
          return UiSyncStatus(
            key: ValueKey(('feature', widget.feature)),
            activity: SyncActivity.idle,
            updatedAt: null,
            onRefresh: refresh,
            refreshTooltip: refreshTooltip,
          );
        }
        return ValueListenableBuilder<SlotState<dynamic>>(
          valueListenable: slot,
          builder: (context, state, _) {
            final hasContent = state.hasData || state.updatedAt != null;
            final rawActivity = widget.shell._pulling != 0 || !hasContent
                ? SyncActivity.idle
                : state.activity;
            final userRefreshing =
                hasContent &&
                widget.shell._pulling == 0 &&
                widget.shell._refreshes.containsKey(widget.feature);
            final data = state.data;
            final updatedAt =
                state.updatedAt ??
                (data is ReadMetadata ? data.evidence?.fetchedAt : null);
            return UiSyncStatus(
              key: ValueKey(('feature', widget.feature)),
              activity: userRefreshing
                  ? SyncActivity.userRefreshing
                  : rawActivity,
              updatedAt: updatedAt,
              onRefresh: refresh,
              refreshTooltip: refreshTooltip,
            );
          },
        );
      },
    );
  }

  Widget _buildPageBody({required bool isCurrentRoute}) {
    final shell = widget.shell;
    final host = shell._host;
    final store = _store;
    if (_isCgyyLockCode) {
      return UbaaCgyyLockDisplayView(
        open: host.cgyyOpenLockDisplay,
        read: host.cgyyReadLockDisplay,
        visible: isCurrentRoute,
        refreshRevision: shell._lockRefreshRevision,
      );
    }
    if (_isCgyyOrderDetail) {
      return CgyyOrderDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        orderId: widget.initialQuery!.orderId!,
        onCancel: shell._hasWriteCommands && host.cgyyCancel != null
            ? shell._startCgyyCancelWrite
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (_isBykcCourseDetail) {
      return BykcCourseDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: int.tryParse(widget.initialQuery!.courseId!) ?? 0,
        previewItem: widget.bykcPreviewItem,
        visible: isCurrentRoute,
        agenda: shell._bykcAgendaContext,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onOpenChosenList: () => shell._pushFeatureRoute(
          FeatureId.bykc,
          initialQuery: const FeatureQuery(
            view: FeatureQueryView.bykcChosenCourses,
          ),
          forceInitialQuery: true,
          restoreDetailAsList: false,
          isRootRoute: false,
          fromHome: false,
          recordVisit: false,
        ),
        onWrite: !shell._hasWriteCommands || host.bykcCourseAction == null
            ? null
            : shell._startBykcWrite,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (_isBykcChosenDetail) {
      return BykcChosenDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: int.tryParse(widget.initialQuery!.courseId!) ?? 0,
        recordId: widget.bykcChosenRecordId,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onWrite: !shell._hasWriteCommands || host.bykcCourseAction == null
            ? null
            : shell._startBykcWrite,
        onSign: !shell._hasWriteCommands || host.bykcSign == null
            ? null
            : shell._startBykcSignWrite,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (_isBykcProfile) {
      return BykcProfilePage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (_isSpocDetail) {
      return SpocDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        assignmentId: widget.initialQuery!.assignmentId!,
        files: host.spocFiles,
        pickFile: host.pickSpocFile,
        onSubmit: shell._hasWriteCommands && host.spocSubmit != null
            ? shell._startSpocSubmitWrite
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (_isJudgeDetail) {
      return JudgeDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: widget.initialQuery!.courseId!,
        assignmentId: widget.initialQuery!.assignmentId!,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    return switch (widget.feature) {
      FeatureId.schedule => SchedulePage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        visible: isCurrentRoute,
        initialTerm: widget.initialQuery?.term,
        initialWeek: widget.initialQuery?.week,
        loadTerms: host.loadScheduleTerms,
        loadWeeks: host.loadScheduleWeeks,
        imports: host.scheduleImports,
        onSave: host.saveScheduleImport,
        onCancelImport: host.cancelScheduleImport,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
        onRegisterSelectTerm: _registerSelectTerm,
      ),
      FeatureId.classroom => ClassroomPage(
        store: store,
        initialCampus: widget.initialQuery?.campus,
        initialDate: widget.initialQuery?.date,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.evaluation => EvaluationPage(
        slot: store.evaluation,
        onRefresh: () => store.refreshCoreSlot(
          CoreSlotId.evaluation,
          userInitiated: true,
          forceRefresh: true,
        ),
        onEnsureLoaded: () => store.refreshCoreSlot(
          CoreSlotId.evaluation,
          userInitiated: false,
          forceRefresh: false,
        ),
        onSubmit: shell._hasWriteCommands ? shell._startEvaluation : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.libbook => LibbookPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialTab:
            widget.initialQuery?.view == FeatureQueryView.libbookBookings
            ? LibbookTab.bookings
            : LibbookTab.reservation,
        onReserve: shell._hasWriteCommands && host.libbookReserve != null
            ? shell._startLibbookReserveWrite
            : null,
        onCancel: shell._hasWriteCommands && host.libbookCancel != null
            ? shell._startLibbookCancelWrite
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.ygdk => YgdkPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        classifyId: widget.initialQuery?.siteId,
        reminder: (
          settings: shell._effectiveReminder,
          error: shell._reminderError,
          onChanged: host.saveYgdkReminder == null
              ? null
              : shell._setReminderEnabled,
        ),
        onSubmit: shell._hasYgdkSubmissionCapabilities
            ? shell._startYgdkSubmitWrite
            : null,
        onPickPhoto: host.ygdkPickPhoto,
        onCapturePhoto: host.ygdkCapturePhoto,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.signin => SigninPage(
        slot: store.signinToday,
        onRefresh: () => store.refreshCoreSlot(
          CoreSlotId.signinToday,
          userInitiated: true,
          forceRefresh: true,
        ),
        onEnsureLoaded: () => store.refreshCoreSlot(
          CoreSlotId.signinToday,
          userInitiated: false,
          forceRefresh: false,
        ),
        signin: host.signin,
        initialFilter: switch (widget.initialQuery?.view) {
          FeatureQueryView.signinPending => SigninFilter.pending,
          FeatureQueryView.signinCompleted => SigninFilter.completed,
          _ => SigninFilter.all,
        },
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.cgyy || FeatureId.hangzhouCgyy => CgyyPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        hangzhou: widget.feature == FeatureId.hangzhouCgyy,
        initialTab: widget.initialQuery?.view == FeatureQueryView.cgyyOrders
            ? CgyyTab.orders
            : CgyyTab.reservation,
        onTabChanged: (tab) {
          shell._featureMemory
              .of(widget.feature)
              .activeQuery = tab == CgyyTab.orders
              ? const FeatureQuery(view: FeatureQueryView.cgyyOrders)
              : null;
        },
        initialSiteId: widget.initialQuery?.siteId,
        initialDate: widget.initialQuery?.date,
        onlyAvailable: shell._cgyyOnlyAvailable,
        onShowAll: () =>
            shell._updateShell(() => shell._cgyyOnlyAvailable = false),
        loadPurposes: host.cgyyLoadPurposes,
        loadDefaults: host.cgyyLoadDefaults,
        saveDefaults: host.cgyySaveDefaults,
        onSubmit:
            widget.feature == FeatureId.cgyy &&
                shell._hasWriteCommands &&
                host.cgyySubmit != null
            ? shell._startCgyySubmitWrite
            : null,
        onCancel:
            widget.feature == FeatureId.cgyy &&
                shell._hasWriteCommands &&
                host.cgyyCancel != null
            ? shell._startCgyyCancelWrite
            : null,
        hangzhouCallbacks: widget.feature == FeatureId.hangzhouCgyy
            ? shell._hangzhouCgyyWrite
            : null,
        onOpenLockCode: widget.feature == FeatureId.cgyy
            ? () => shell._pushFeatureRoute(
                FeatureId.cgyy,
                initialQuery: const FeatureQuery(
                  view: FeatureQueryView.cgyyLockCode,
                ),
                forceInitialQuery: true,
                restoreDetailAsList: false,
                isRootRoute: false,
                fromHome: false,
                recordVisit: false,
              )
            : null,
        onOpenOrderDetail: widget.feature == FeatureId.cgyy
            ? (orderId) => shell._pushFeatureRoute(
                FeatureId.cgyy,
                initialQuery: FeatureQuery(
                  view: FeatureQueryView.cgyyOrderDetail,
                  orderId: orderId,
                ),
                forceInitialQuery: true,
                restoreDetailAsList: false,
                isRootRoute: false,
                fromHome: false,
                recordVisit: false,
              )
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.bykc => BykcPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialTab: switch (widget.initialQuery?.view) {
          FeatureQueryView.bykcChosenCourses => BykcTab.chosen,
          FeatureQueryView.bykcStatistics => BykcTab.statistics,
          _ => BykcTab.catalog,
        },
        visible: isCurrentRoute,
        filters: shell._bykcPrefs.value,
        onFiltersChanged: (value) => unawaited(shell._saveBykcFilters(value)),
        filterError: shell._bykcPrefs.error,
        agenda: shell._bykcAgendaContext,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onOpenCourseDetail: (item) => shell._pushFeatureRoute(
          FeatureId.bykc,
          initialQuery: FeatureQuery(
            view: FeatureQueryView.bykcDetail,
            courseId: '${item.course.id}',
          ),
          forceInitialQuery: true,
          restoreDetailAsList: false,
          isRootRoute: false,
          fromHome: false,
          recordVisit: false,
          bykcPreviewItem: item,
        ),
        onOpenChosenDetail: (course) => shell._pushFeatureRoute(
          FeatureId.bykc,
          initialQuery: FeatureQuery(
            view: FeatureQueryView.bykcChosenCourses,
            courseId: '${course.courseId}',
          ),
          forceInitialQuery: true,
          restoreDetailAsList: false,
          isRootRoute: false,
          fromHome: false,
          recordVisit: false,
          bykcChosenRecordId: course.id,
        ),
        onWrite: !shell._hasWriteCommands || host.bykcCourseAction == null
            ? null
            : shell._startBykcWrite,
        onSign: !shell._hasWriteCommands || host.bykcSign == null
            ? null
            : shell._startBykcSignWrite,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.exam => ExamPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialTerm: widget.initialQuery?.term,
        initialFilter: switch (widget.initialQuery?.view) {
          FeatureQueryView.examArranged => ExamFilter.arranged,
          FeatureQueryView.examNotArranged => ExamFilter.notArranged,
          _ => ExamFilter.all,
        },
        onFilterChanged: (filter) {
          shell._featureMemory
              .of(FeatureId.exam)
              .activeQuery = switch (filter) {
            ExamFilter.all => null,
            ExamFilter.arranged => const FeatureQuery(
              view: FeatureQueryView.examArranged,
            ),
            ExamFilter.notArranged => const FeatureQuery(
              view: FeatureQueryView.examNotArranged,
            ),
          };
        },
        loadTerms: host.loadExamTerms,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.grades => GradesPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        visible: isCurrentRoute,
        initialTermCode: widget.initialQuery?.term,
        initialFilter: switch (widget.initialQuery?.view) {
          FeatureQueryView.gradesScored => GradeScoreFilter.scored,
          FeatureQueryView.gradesMissing => GradeScoreFilter.missing,
          _ => GradeScoreFilter.all,
        },
        loadAllGrades: host.loadAllGrades,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.spoc => SpocPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        onOpenDetail: (assignmentId) => shell._pushFeatureRoute(
          FeatureId.spoc,
          initialQuery: FeatureQuery(
            view: FeatureQueryView.spocDetail,
            assignmentId: assignmentId,
          ),
          forceInitialQuery: true,
          restoreDetailAsList: false,
          isRootRoute: false,
          fromHome: false,
          recordVisit: false,
        ),
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.judge => JudgePage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialIncludeExpired: widget.initialQuery?.includeExpired ?? false,
        onOpenDetail: (courseId, assignmentId, includeExpired) =>
            shell._pushFeatureRoute(
              FeatureId.judge,
              initialQuery: FeatureQuery(
                view: FeatureQueryView.judgeDetail,
                courseId: courseId,
                assignmentId: assignmentId,
                includeExpired: includeExpired,
              ),
              forceInitialQuery: true,
              restoreDetailAsList: false,
              isRootRoute: false,
              fromHome: false,
              recordVisit: false,
            ),
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    _ShellEnvScope.depend(context);
    final shell = widget.shell;
    final feature = widget.feature;
    final memory = shell._featureMemory.of(feature);
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final headerSpec = UiShellHeaderSpec(
      visiblePage: UbaaShellNavigation._emptyVisiblePage,
      slots: shell._appBarSlot,
      goBack: _handleBack,
      selectTerm: () => _selectTermAction?.call(),
      connectionStatus: shell._host.connectionStatus,
      onReconnect: shell._host.onReconnect,
      onCompleteLogin: shell._host.onCompleteLogin,
      syncStatusBuilder: (_, refresh) =>
          _buildTypedSyncStatus(context, refresh),
      touchRefresh: touchRefresh,
    );
    return ValueListenableBuilder<Route<dynamic>?>(
      valueListenable: widget.observer.topRoute,
      builder: (context, topRoute, _) {
        final isCurrentRoute = identical(topRoute, widget.route);
        final body = _buildPageBody(isCurrentRoute: isCurrentRoute);
        return PopScope<void>(
          canPop: !shell._writeBusy,
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: uiShellPane(
              maxWidth: UbaaTheme.pageMaxWidth,
              wide: wide,
              header: headerSpec.build(
                context,
                wide: wide,
                atRoot: false,
                feature: feature,
                rootTitle: '',
                titleOverride: _titleOverride,
                refreshAction: _triggerRefresh,
                backTooltip: isCurrentRoute,
              ),
              body: PageStorage(
                bucket: memory.storage,
                child: PageSearchMemoryScope.map(
                  storage: shell._typedSearchMemory,
                  child: shell._courseEntries(widget.initialQuery?.term, body),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
