part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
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
        builder: (routeContext) => _FeatureRouteHost(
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
        FeatureId.libbook => LibbookDetailView.forPage(
          page,
          onReserve: _hasWriteCommands && _host.libbookReserve != null
              ? _startLibbookReserveWrite
              : null,
          onCancel: _hasWriteCommands && _host.libbookCancel != null
              ? _startLibbookCancelWrite
              : null,
          writeBusy: _directWriteActive != null || _bykcWriteActive != null,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.ygdk => _buildYgdkDetail(page),
        FeatureId.cgyy || FeatureId.hangzhouCgyy => _buildCgyyDetail(page),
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
        FeatureId.evaluation => EvaluationDetailView.forPage(
          page,
          visible: page.isCurrent,
          readCacheEpoch: _contentEpoch,
          onSubmit: _hasWriteCommands ? _startEvaluation : null,
          writeBusy: _writeBusy,
        ),
        FeatureId.signin => SigninDetailView.forPage(
          page,
          signin: _host.signin,
          visible: page.isCurrent,
          readCacheEpoch: _contentEpoch,
        ),
        FeatureId.classroom => FeatureDetailView(
          key: page.pageKey,
          visible: page.isCurrent,
          writeBusy: _directWriteActive != null || _bykcWriteActive != null,
          feature: feature,
          snapshot: page.snapshot,
          paginationGeneration: page.paging.generation,
          loadingMore: page.paging.loading,
          moreError: page.paging.error,
          hasMore: page.paging.hasMore,
          onLoadMore: page.paging.onLoadMore,
          query: page.query,
          backLabel: page.backLabel,
          onBack: page.onBack,
          onRetry: page.onRetry,
          onQuery: page.onQuery,
          onNavigate: page.onNavigate,
          onSwitchView: page.onSwitchView,
          readCacheEpoch: _contentEpoch,
        ),
      };

  YgdkDetailView _buildYgdkDetail(FeatureReadPage page) =>
      YgdkDetailView.forPage(
        page,
        reminder: (
          settings: _effectiveReminder,
          error: _reminderError,
          onChanged: _host.saveYgdkReminder == null
              ? null
              : _setReminderEnabled,
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onSubmit: _hasYgdkSubmissionCapabilities ? _startYgdkSubmitWrite : null,
        onPickPhoto: _host.ygdkPickPhoto,
        onCapturePhoto: _host.ygdkCapturePhoto,
      );

  CgyyDetailView _buildCgyyDetail(FeatureReadPage page) =>
      CgyyDetailView.forPage(
        page,
        visible: page.isCurrent,
        hangzhou: page.snapshot.feature == FeatureId.hangzhouCgyy
            ? _hangzhouCgyyWrite
            : null,
        openLockDisplay: _host.cgyyOpenLockDisplay,
        readLockDisplay: _host.cgyyReadLockDisplay,
        loadPurposes: _host.cgyyLoadPurposes,
        loadDefaults: _host.cgyyLoadDefaults,
        saveDefaults: _host.cgyySaveDefaults,
        presentation: (
          lockRefreshRevision: _lockRefreshRevision,
          onlyAvailable: _cgyyOnlyAvailable,
          onShowAll: () => _updateShell(() => _cgyyOnlyAvailable = false),
        ),
        writeBusy: _directWriteActive != null || _bykcWriteActive != null,
        readCacheEpoch: _contentEpoch,
        onCancel: _hasWriteCommands && _host.cgyyCancel != null
            ? _startCgyyCancelWrite
            : null,
        onSubmit: _hasWriteCommands && _host.cgyySubmit != null
            ? _startCgyySubmitWrite
            : null,
      );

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
              : (query) =>
                    feature == FeatureId.cgyy &&
                        query.view == FeatureQueryView.cgyyLockCode
                    ? Future<void>.value()
                    : host.queryFeature!(feature, query),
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
            enabled:
                page.isCurrent &&
                !shell._writeBusy &&
                !(feature == FeatureId.cgyy &&
                    page.query?.view == FeatureQueryView.cgyyLockCode),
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
