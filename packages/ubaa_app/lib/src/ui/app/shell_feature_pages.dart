part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
  bool _isTypedFeature(FeatureId feature) =>
      feature == FeatureId.classroom ||
      feature == FeatureId.evaluation ||
      feature == FeatureId.libbook ||
      feature == FeatureId.ygdk ||
      feature == FeatureId.signin ||
      feature == FeatureId.cgyy ||
      feature == FeatureId.hangzhouCgyy;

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
    (int, int)? bykcChosenKey,
    FeatureSnapshot? bykcCatalog,
    ValueChanged<FeatureSnapshot>? onParentSnapshotUpdated,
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
                bykcChosenKey: bykcChosenKey,
                bykcCatalog: bykcCatalog,
                onParentSnapshotUpdated: onParentSnapshotUpdated,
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
      switch (feature) {
        FeatureId.bykc => _buildBykcDetail(page),
        FeatureId.spoc || FeatureId.judge => _buildAssignmentDetail(page),
        FeatureId.schedule => ScheduleDetailView.forPage(
          page,
          visible: page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadTerms: _host.loadScheduleTerms,
          loadWeeks: _host.loadScheduleWeeks,
          imports: _host.scheduleImports,
          onSave: _host.saveScheduleImport,
          onCancelImport: _host.cancelScheduleImport,
        ),
        FeatureId.exam => ExamDetailView.forPage(
          page,
          visible: page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadTerms: _host.loadExamTerms,
        ),
        FeatureId.grades => GradesDetailView.forPage(
          page,
          visible: page.isCurrent,
          readCacheEpoch: _contentEpoch,
          loadAllGrades: _host.loadAllGrades,
        ),
        FeatureId.classroom ||
        FeatureId.evaluation ||
        FeatureId.libbook ||
        FeatureId.ygdk ||
        FeatureId.signin ||
        FeatureId.cgyy ||
        FeatureId.hangzhouCgyy => const SizedBox.shrink(),
      };

  AssignmentDetailView _buildAssignmentDetail(FeatureReadPage page) {
    final spoc = page.snapshot.feature == FeatureId.spoc;
    return AssignmentDetailView.forPage(
      page,
      writeBusy: _directWriteActive != null || _bykcWriteActive != null,
      readCacheEpoch: _contentEpoch,
      files: spoc ? _host.spocFiles : null,
      pickFile: spoc ? _host.pickSpocFile : null,
      onSubmit: spoc && _hasWriteCommands && _host.spocSubmit != null
          ? _startSpocSubmitWrite
          : null,
    );
  }

  BykcDetailView _buildBykcDetail(FeatureReadPage page) =>
      BykcDetailView.forPage(
        page,
        visible: page.isCurrent,
        readCacheEpoch: _contentEpoch,
        writeBusy: _directWriteActive != null,
        chosenDetail: page.bykc.chosenDetail,
        listCourse: page.bykc.listCourse,
        pendingCourseId: _bykcWriteActive?.$2,
        openChosen: page.bykc.openChosen,
        filters: _bykcPrefs.value,
        onFiltersChanged: (value) => unawaited(_saveBykcFilters(value)),
        filterError: _bykcPrefs.error,
        agenda: _bykcAgendaContext,
        onWrite: !_hasWriteCommands || _host.bykcCourseAction == null
            ? null
            : _startBykcWrite,
        onSign: !_hasWriteCommands || _host.bykcSign == null
            ? null
            : _startBykcSignWrite,
      );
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
    required this.bykcChosenKey,
    required this.bykcCatalog,
    required this.onParentSnapshotUpdated,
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
  final (int, int)? bykcChosenKey;
  final FeatureSnapshot? bykcCatalog;
  final ValueChanged<FeatureSnapshot>? onParentSnapshotUpdated;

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
          bykcChosenKey: widget.bykcChosenKey,
          bykcCatalog: widget.bykcCatalog,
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
          onParentSnapshotUpdated: widget.onParentSnapshotUpdated,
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
                  final catalog =
                      target.feature == FeatureId.bykc &&
                          target.query.view == FeatureQueryView.bykcDetail &&
                          (_controller?.query?.view ??
                                  FeatureQueryView.summary) ==
                              FeatureQueryView.summary
                      ? (_controller?.feed.snapshot ?? _controller?.snapshot)
                      : null;
                  shell._pushFeatureRoute(
                    target.feature,
                    initialQuery: target.query,
                    forceInitialQuery: true,
                    restoreDetailAsList: false,
                    isRootRoute: false,
                    fromHome: false,
                    recordVisit: false,
                    bykcCatalog: catalog,
                  );
                },
          onOpenBykcChosen: (detail, parent) {
            final value = detail.presentation;
            if (value is! BykcChosenPresentation ||
                value.courseId <= 0 ||
                host.queryFeature == null) {
              return;
            }
            shell._pushFeatureRoute(
              FeatureId.bykc,
              initialQuery: FeatureQuery(
                view: FeatureQueryView.bykcChosenCourses,
                courseId: '${value.courseId}',
              ),
              forceInitialQuery: true,
              restoreDetailAsList: false,
              isRootRoute: false,
              fromHome: false,
              recordVisit: false,
              bykcChosenKey: (value.recordId, value.courseId),
              onParentSnapshotUpdated: parent.applyExternalChosenSnapshot,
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

/// 面向已迁移类型化功能页（`classroom`、`evaluation`、`libbook`、`ygdk`、`signin`、`cgyy`、`hangzhouCgyy`）的轻量路由宿主。
class _TypedFeatureRouteHost extends StatefulWidget {
  const _TypedFeatureRouteHost({
    required this.shell,
    required this.route,
    required this.observer,
    required this.feature,
    required this.initialQuery,
    required this.isRootRoute,
  });

  final _UbaaMainShellState shell;
  final Route<dynamic> route;
  final TabRouteObserver observer;
  final FeatureId feature;
  final FeatureQuery? initialQuery;
  final bool isRootRoute;

  @override
  State<_TypedFeatureRouteHost> createState() => _TypedFeatureRouteHostState();
}

class _TypedFeatureRouteHostState extends State<_TypedFeatureRouteHost> {
  final ValueNotifier<ResourceSlot<dynamic>?> _syncSlot =
      ValueNotifier<ResourceSlot<dynamic>?>(null);
  ResourceStore? _fallbackStore;
  Future<void> Function()? _refreshAction;
  bool _disposed = false;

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

  String? get _titleOverride {
    if (_isCgyyLockCode) return '查看密码';
    if (_isCgyyOrderDetail) return '预约详情';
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
  ) => ValueListenableBuilder<ResourceSlot<dynamic>?>(
    valueListenable: _syncSlot,
    builder: (context, slot, _) {
      if (slot == null || slot.isDisposed) {
        return UiSyncStatus(
          key: ValueKey(('feature', widget.feature)),
          activity: SyncActivity.idle,
          updatedAt: null,
          onRefresh: refresh,
          refreshTooltip: '刷新当前查询',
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
            refreshTooltip: '刷新当前查询',
          );
        },
      );
    },
  );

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
    return switch (widget.feature) {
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
      _ => const SizedBox.shrink(),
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
      selectTerm: () {},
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
                  child: body,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
