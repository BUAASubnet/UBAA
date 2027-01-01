part of 'shell.dart';

extension UbaaShellFeaturePages on _UbaaMainShellState {
  void _pushFeatureRoute(
    FeatureNavigationTarget target, {
    bool fromHome = false,
    bool recordVisit = false,
    int? orderId,
    bool replaceTopFeature = false,
    bool forceRefresh = false,
    BykcCourseCatalogItem? bykcPreviewItem,
    int? bykcChosenRecordId,
  }) {
    final feature = target.feature;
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
      late final PageRoute<void> route;
      route = shellRoute<void>(
        context: navigator.context,
        settings: RouteSettings(
          name: 'feature:${feature.name}:$routeId',
          arguments: FeatureRouteInfo(feature),
        ),
        builder: (routeContext) => _FeatureRouteHost(
          shell: this,
          route: route,
          observer: observer,
          target: target,
          fromHome: fromHome,
          forceRefresh: forceRefresh,
          orderId: orderId,
          bykcPreviewItem: bykcPreviewItem,
          bykcChosenRecordId: bykcChosenRecordId,
        ),
      );
      if (replaceTopFeature && observer.topInfo is FeatureRouteInfo) {
        final stale = observer.currentRoute;
        if (stale != null && !stale.isFirst) navigator.removeRoute(stale);
      }
      unawaited(navigator.push(route));
    });
  }
}

class _FeatureRouteHost extends StatefulWidget {
  const _FeatureRouteHost({
    required this.shell,
    required this.route,
    required this.observer,
    required this.target,
    required this.fromHome,
    this.forceRefresh = false,
    this.orderId,
    this.bykcPreviewItem,
    this.bykcChosenRecordId,
  });

  final _UbaaMainShellState shell;
  final Route<dynamic> route;
  final TabRouteObserver observer;
  final FeatureNavigationTarget target;
  FeatureId get feature => target.feature;
  final bool fromHome;
  final bool forceRefresh;
  final int? orderId;
  final BykcCourseCatalogItem? bykcPreviewItem;
  final int? bykcChosenRecordId;

  @override
  State<_FeatureRouteHost> createState() => _FeatureRouteHostState();
}

class _FeatureRouteHostState extends State<_FeatureRouteHost> {
  ResourceSlot<dynamic>? _syncSlot;
  final _syncState = ValueNotifier<SlotState<dynamic>?>(null);
  ResourceStore? _fallbackStore;
  Future<void> Function()? _refreshAction;
  VoidCallback? _selectTermAction;
  late bool _pendingForceRefresh =
      widget.forceRefresh && widget.feature != FeatureId.schedule;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    if (_pendingForceRefresh && widget.target is OpenCgyyLockCodeTarget) {
      _pendingForceRefresh = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && mounted) unawaited(_triggerRefresh());
      });
    }
  }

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
          identical(widget.shell._featureRefreshes[widget.feature], previous)) {
        widget.shell._featureRefreshes.remove(widget.feature);
      }
    } else {
      widget.shell._featureRefreshes[widget.feature] = action;
      if (_pendingForceRefresh) {
        _pendingForceRefresh = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_disposed && mounted) unawaited(_triggerRefresh());
        });
      }
    }
  }

  void _setSyncSlot(ResourceSlot<dynamic>? slot) {
    if (_disposed || identical(_syncSlot, slot)) return;
    _syncSlot?.removeListener(_updateSyncState);
    _syncSlot = slot;
    slot?.addListener(_updateSyncState);
    _updateSyncState();
  }

  void _updateSyncState() {
    void publish() {
      if (!_disposed) _syncState.value = _syncSlot?.value;
    }

    // 页面在 didUpdateWidget 中刷新时，等本帧构建结束再通知同级顶栏。
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => publish());
    } else {
      publish();
    }
  }

  String? get _term => switch (widget.target) {
    OpenFeatureRootTarget(:final term) ||
    OpenScheduleTarget(:final term) => term,
    _ => null,
  };

  String? get _titleOverride => switch (widget.target) {
    OpenCgyyLockCodeTarget() => '查看密码',
    OpenCgyyOrdersTarget() when widget.orderId != null => '预约详情',
    OpenBykcCourseTarget(courseId: _?) => '课程详情',
    OpenSpocDetailTarget() || OpenJudgeDetailTarget() => '作业详情',
    OpenFeatureRootTarget() ||
    OpenScheduleTarget() ||
    OpenCgyyOrdersTarget() ||
    OpenLibbookBookingsTarget() ||
    OpenBykcCourseTarget() => null,
  };

  Future<void> _triggerRefresh() {
    if (widget.target is OpenCgyyLockCodeTarget) {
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
          widget.shell._featureRefreshes[widget.feature],
          _refreshAction,
        )) {
      widget.shell._featureRefreshes.remove(widget.feature);
    }
    _syncSlot?.removeListener(_updateSyncState);
    _syncState.dispose();
    _fallbackStore?.dispose();
    super.dispose();
  }

  Widget _buildSyncStatus(Future<void> Function()? refresh) {
    final refreshTooltip =
        widget.feature == FeatureId.schedule &&
            widget.shell._host.saveScheduleImport != null
        ? '刷新'
        : '刷新当前查询';
    return ValueListenableBuilder<SlotState<dynamic>?>(
      valueListenable: _syncState,
      builder: (context, state, _) {
        final hasContent = state?.hasData == true || state?.updatedAt != null;
        final rawActivity = widget.shell._pulling != 0 || !hasContent
            ? SyncActivity.idle
            : state!.activity;
        final userRefreshing =
            hasContent &&
            widget.shell._pulling == 0 &&
            widget.shell._refreshes.containsKey(widget.feature);
        final data = state?.data;
        final updatedAt =
            state?.updatedAt ??
            (data is ReadMetadata ? data.evidence?.fetchedAt : null);
        return UiSyncStatus(
          key: ValueKey(('feature', widget.feature)),
          activity: userRefreshing ? SyncActivity.userRefreshing : rawActivity,
          updatedAt: updatedAt,
          onRefresh: refresh,
          refreshTooltip: refreshTooltip,
        );
      },
    );
  }

  Widget _buildPageBody({required bool isCurrentRoute}) {
    final shell = widget.shell;
    final host = shell._host;
    final store = _store;
    if (widget.target is OpenCgyyLockCodeTarget) {
      return UbaaCgyyLockDisplayView(
        open: host.cgyyOpenLockDisplay,
        read: host.cgyyReadLockDisplay,
        visible: isCurrentRoute,
        refreshRevision: shell._lockRefreshRevision,
      );
    }
    if (widget.orderId case final orderId?) {
      return CgyyOrderDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        orderId: orderId,
        onCancel: shell._hasWriteCommands && host.cgyyCancel != null
            ? shell._startCgyyCancelWrite
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (widget.target case OpenBykcCourseTarget(
      courseId: final courseId?,
    ) when widget.bykcChosenRecordId == null) {
      return BykcCourseDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: courseId,
        previewItem: widget.bykcPreviewItem,
        visible: isCurrentRoute,
        agenda: shell._bykcAgendaContext,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onOpenChosenList: () =>
            shell._pushFeatureRoute(const OpenBykcCourseTarget(courseId: null)),
        onWrite: !shell._hasWriteCommands || host.bykcCourseAction == null
            ? null
            : shell._startBykcWrite,
        onLoadImage: host.loadBykcCourseImage,
        onSaveImage: host.saveBykcCourseImage,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (widget.target case OpenBykcCourseTarget(courseId: final courseId?)) {
      return BykcChosenDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: courseId,
        recordId: widget.bykcChosenRecordId,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onWrite: !shell._hasWriteCommands || host.bykcCourseAction == null
            ? null
            : shell._startBykcWrite,
        onSign: !shell._hasWriteCommands || host.bykcSign == null
            ? null
            : shell._startBykcSignWrite,
        onLoadImage: host.loadBykcCourseImage,
        onSaveImage: host.saveBykcCourseImage,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    if (widget.target case OpenSpocDetailTarget(:final assignmentId)) {
      return SpocDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        assignmentId: assignmentId,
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
    if (widget.target case OpenJudgeDetailTarget(
      :final courseId,
      :final assignmentId,
    )) {
      return JudgeDetailPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        courseId: courseId,
        assignmentId: assignmentId,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      );
    }
    return switch (widget.feature) {
      FeatureId.schedule => SchedulePage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        visible: isCurrentRoute,
        initialTerm: _term,
        initialWeek: switch (widget.target) {
          OpenScheduleTarget(:final week) => week,
          _ => null,
        },
        initialForceRefresh: widget.forceRefresh,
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
        submitProgress: host.evaluationSubmitProgress,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.libbook => LibbookPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialTab: widget.target is OpenLibbookBookingsTarget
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
        reminder: (
          settings: shell._effectiveReminder ?? shell._reminderSettings,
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
        store: store,
        cacheEpoch: shell._contentEpoch,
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
        initialFilter: widget.fromHome
            ? SigninFilter.pending
            : SigninFilter.all,
        writesEnabled: shell._hasWriteCommands && !host.connecting,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.cgyy || FeatureId.hangzhouCgyy => CgyyPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        hangzhou: widget.feature == FeatureId.hangzhouCgyy,
        initialTab: widget.target is OpenCgyyOrdersTarget
            ? CgyyTab.orders
            : shell._cgyyTabs[widget.feature] ?? CgyyTab.reservation,
        onTabChanged: (tab) => shell._cgyyTabs[widget.feature] = tab,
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
            ? () => shell._pushFeatureRoute(const OpenCgyyLockCodeTarget())
            : null,
        onOpenOrderDetail: widget.feature == FeatureId.cgyy
            ? (orderId) => shell._pushFeatureRoute(
                const OpenCgyyOrdersTarget(),
                orderId: orderId,
              )
            : null,
        writeBusy: shell._writeBusy,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.bykc => BykcPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        initialTab: widget.target is OpenBykcCourseTarget
            ? BykcTab.chosen
            : BykcTab.catalog,
        visible: isCurrentRoute,
        filters: shell._bykcPrefs.value,
        onFiltersChanged: (value) => unawaited(shell._saveBykcFilters(value)),
        filterError: shell._bykcPrefs.error,
        agenda: shell._bykcAgendaContext,
        pendingCourseId: shell._bykcWriteActive?.$2,
        writeBusy: shell._directWriteActive != null,
        onOpenCourseDetail: (item) => shell._pushFeatureRoute(
          OpenBykcCourseTarget(courseId: item.course.id),
          bykcPreviewItem: item,
        ),
        onOpenChosenDetail: (course) => shell._pushFeatureRoute(
          OpenBykcCourseTarget(courseId: course.courseId),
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
        initialTerm: _term,
        initialFilter: widget.fromHome
            ? ExamFilter.arranged
            : shell._examFilter,
        onFilterChanged: (filter) => shell._examFilter = filter,
        loadTerms: host.loadExamTerms,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.grades => GradesPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        visible: isCurrentRoute,
        initialTermCode: _term,

        loadAllGrades: host.loadAllGrades,
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.spoc => SpocPage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        onOpenDetail: (assignmentId) => shell._pushFeatureRoute(
          OpenSpocDetailTarget(assignmentId: assignmentId),
        ),
        onRegisterRefresh: _registerRefresh,
        onSyncSlotChanged: _setSyncSlot,
      ),
      FeatureId.judge => JudgePage(
        store: store,
        cacheEpoch: shell._contentEpoch,
        onOpenDetail: (courseId, assignmentId) => shell._pushFeatureRoute(
          OpenJudgeDetailTarget(courseId: courseId, assignmentId: assignmentId),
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
    final bucket = shell._pageStorage.putIfAbsent(
      feature,
      PageStorageBucket.new,
    );
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final headerSpec = UiShellHeaderSpec(
      slots: shell._appBarSlot,
      goBack: _handleBack,
      selectTerm: () => _selectTermAction?.call(),
      connectionStatus: shell._host.connectionStatus,
      onReconnect: shell._host.onReconnect,
      onCompleteLogin: shell._host.onCompleteLogin,
      syncStatusBuilder: _buildSyncStatus,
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
                bucket: bucket,
                child: PageSearchMemoryScope.map(
                  storage: shell._searchMemory,
                  child: shell._courseEntries(_term, body),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
