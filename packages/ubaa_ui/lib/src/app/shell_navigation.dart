part of 'shell.dart';

extension UbaaShellNavigation on _UbaaMainShellState {
  void _openAgenda([DateTime? date]) {
    if (_writeBusy) return;
    if (date == null) {
      _agendaTodoRequest++;
    } else {
      _widgetDateRequest++;
    }
    _selectTab(UiDestination.agenda.index, agendaDate: date);
  }

  void _goBack() {
    _navigationGeneration++;
    if (_openedFeature == null && _hubPage != null) {
      _changeNavigation(() => _hubPage = null);
      return;
    }
    if (_utilityPage == '云盘' && _bhpanBack.handleBack()) return;
    if (_utilityPage != null) {
      _changeNavigation(() => _utilityPage = null);
    } else {
      _readPageKeys[_openedFeature]?.currentState?.goBack();
    }
  }

  void _selectTab(int index, {bool fromSwipe = false, DateTime? agendaDate}) {
    if (fromSwipe && index == _selectedIndex) return;
    if (widget.writeState.intent != null) {
      // 写入进行中不能换页；滑动已移动的页面退回原位。
      if (fromSwipe && _tabPager.hasClients) {
        _tabPager.jumpToPage(_selectedIndex);
      }
      return;
    }
    _changeNavigation(() {
      _selectedIndex = index;
      _hubPage = null;
      _utilityPage = null;
      _openedFeature = null;
      _widgetAgendaDate = agendaDate;
    });
    if (!fromSwipe &&
        index < UiDestination.settings.index &&
        _tabPager.hasClients) {
      _tabPager.jumpToPage(index);
    }
    if (index == UiDestination.me.index) _ensureCampusAccountLoaded();
  }

  DateTime? _takeAgendaDate() {
    if (_selectedIndex != UiDestination.agenda.index || _openedFeature != null)
      return null;
    final date = _widgetAgendaDate;
    _widgetAgendaDate = null;
    return date;
  }

  void _openUtility(String page) {
    if (widget.writeState.intent != null) return;
    if (page == UiDestination.settings.label &&
        MediaQuery.sizeOf(context).width >= 600) {
      _selectTab(UiDestination.settings.index);
      return;
    }
    _changeNavigation(
      () {
        _openedFeature = null;
        _utilityPage = page;
        _hubPage = null;
      },
      openedFeature: switch (page) {
        '图书馆云打印' => 'cloud_print',
        '云盘' => 'bhpan',
        'iHome' => 'ihome',
        '财务查询' => 'finance',
        '当前借阅' => 'library_loans',
        healthCloudTitle => 'health_cloud',
        _ => null,
      },
    );
  }

  void _openHomeNavigation(FeatureReadNavigation target) {
    final page = _readPageKeys[target.feature]?.currentState;
    _changeNavigation(() {
      _openedFeature = target.feature;
      if (page == null) _pendingHomeTarget = target;
    }, openedFeature: target.feature.wireName);
    _recordFeatureVisit(target.feature);
    if (page != null) {
      unawaited(page.openFromHome(target));
    } else {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _pendingHomeTarget = null,
      );
    }
  }

  void _openHomeTodo(HomeTodo item) {
    final target = item.navigation;
    if (target != null) {
      _openHomeNavigation(target);
    } else if (item.feature == FeatureId.schedule) {
      _selectTab(UiDestination.agenda.index);
    }
  }

  Future<void> Function()? _currentRefreshAction() {
    if (_openedFeature != null) return () => _refreshFeature(_openedFeature!);
    if (_utilityPage == null &&
        _hubPage != null &&
        _selectedIndex == UiDestination.study.index) {
      return widget.onRefreshCourseHub;
    }
    if (_utilityPage == null && _selectedIndex == 0) return _refreshHome;
    if (_onMeTab && widget.campusAccountService != null) {
      return _refreshCampusAccount;
    }
    if (_utilityPage == null && _selectedIndex == UiDestination.study.index) {
      return widget.onRefreshCourseHub;
    }
    return null;
  }

  UiShellPaneSpec _buildRootSpec(bool wide, {required bool secondaryOpen}) {
    final wideAbout = wide && _utilityPage == '关于';
    final rootTitle = wideAbout
        ? '关于'
        : (_selectedIndex == 0
              ? '首页'
              : _UbaaMainShellState._tabs[_selectedIndex].label);
    return UiShellPaneSpec(
      showHeader: wideAbout || _selectedIndex != UiDestination.agenda.index,
      title: rootTitle,
      refresh: wideAbout ? null : _currentRefreshAction(),
      body: KeyedSubtree(
        key: ValueKey<int>(_accountGeneration),
        child: UiRetainedOffscreenSlot(
          active: !secondaryOpen,
          builder: (context) => wideAbout
              ? AboutView(
                  loadVersion: widget.onLoadAppVersion,
                  openLink: widget.onOpenAppLink,
                )
              : _selectedIndex == UiDestination.settings.index
              ? _buildProfile()
              : wide
              ? _buildTabPage(context, _selectedIndex)
              : _buildTabPager(context, secondaryOpen: secondaryOpen),
        ),
      ),
    );
  }

  Widget _buildTwoLayerShell(
    BuildContext context, {
    required bool wide,
    required bool touchRefresh,
    required Widget? createButton,
  }) {
    if (_openedFeature case final feature?) {
      _visitedFeatures.add(feature);
      _lastOpenedFeature = feature;
    }
    final secondaryOpen =
        _openedFeature != null ||
        _hubPage != null ||
        (_utilityPage != null && !(wide && _utilityPage == '关于'));
    final ephemeralOpen = secondaryOpen && _openedFeature == null;
    final persistentFeature = _openedFeature ?? _lastOpenedFeature;
    final outerSwipeDepth = _openedFeature != null && persistentFeature != null
        ? (_readDepths[persistentFeature] ?? 1)
        : 1;
    return UiShellLayers(
      wide: wide,
      secondaryOpen: secondaryOpen,
      resetEpoch: _accountGeneration,
      header: UiShellHeaderSpec(
        visiblePage: _visiblePage,
        slots: _appBarSlot,
        goBack: _goBack,
        selectTerm: () => _readPageKeys[FeatureId.schedule]?.currentState
            ?.selectScheduleTerm(),
        connectionStatus: widget.connectionStatus,
        onReconnect: widget.onReconnect,
        onCompleteLogin: widget.onCompleteLogin,
        syncStatusBuilder: (feature, refresh) =>
            _buildSyncStatus(refresh, feature: feature),
        touchRefresh: touchRefresh,
      ),
      rail: homeRailScroll(context, _buildRailContent(context)),
      root: _buildRootSpec(wide, secondaryOpen: secondaryOpen),
      ephemeral: ephemeralOpen
          ? UiShellPaneSpec(
              title: _utilityPage ?? _hubTitle ?? '',
              refresh:
                  _utilityPage == null &&
                      _hubPage != null &&
                      _selectedIndex == UiDestination.study.index
                  ? widget.onRefreshCourseHub
                  : null,
              body: KeyedSubtree(
                key: ValueKey<Object>((
                  _accountGeneration,
                  _utilityPage,
                  _hubPage,
                )),
                child: _utilityPage != null
                    ? _buildUtilityBody()
                    : _buildHubPage(),
              ),
            )
          : null,
      ephemeralKey: ephemeralOpen ? (_utilityPage, _hubPage) : null,
      featureStack: UiFeatureStackSpec(
        accountGeneration: _accountGeneration,
        openedFeature: _openedFeature,
        persistentFeature: persistentFeature,
        visitedFeatures: _visitedFeatures.toList(growable: false),
        depthRevision: _depthRevision,
        readDepths: _readDepths,
        writeBusy: widget.writeState.intent != null,
        goBack: _goBack,
        onRefreshFeature: persistentFeature != null
            ? () => _refreshFeature(persistentFeature)
            : null,
        buildFeaturePage: _buildFeaturePage,
      ),
      onEdgeSwipeBack:
          touchRefresh &&
              secondaryOpen &&
              widget.writeState.intent == null &&
              outerSwipeDepth <= 1
          ? _goBack
          : null,
      createButton: createButton,
      bottomBar: uiShellBottomBar(
        context,
        selectedIndex: _selectedIndex,
        onSelectTab: _selectTab,
      ),
    );
  }

  Widget _buildUtilityBody() => _utilityPage == '设置' || _utilityPage == '我的资料'
      ? _buildProfile()
      : UiShellUtilityBody(
          page: _utilityPage,
          scopeKey: _pageContentScope,
          connecting: widget.connecting,
          bhpanBack: _bhpanBack,
          bhpanAccess: BhpanAccess(
            service: widget.bhpanService,
            pickFile: widget.onPickBhpanFile,
            pickDownload: widget.onPickBhpanDownload,
            previewFile: widget.onPreviewBhpanFile,
            recordDeliveryFailure: widget.onBhpanDeliveryFailure,
            runWrite: _hasWriteCommands ? _runBhpanWrite : null,
          ),
          cloudPrintAccess: widget.cloudPrintService,
          ihomeService: widget.ihomeService,
          healthCloudRead: widget.healthCloudRead,
          financeService: widget.financeService,
          libraryLoans: UiLibraryLoansConfig(
            read: widget.readLibraryLoans,
            pending: widget.pendingLibraryLoans,
            recheck: widget.onRecheckLibraryLoan,
            renew:
                widget.onPrepareLibraryLoanRenewWrite == null ||
                    !_hasWriteCommands
                ? null
                : _startLibraryLoanRenewWrite,
          ),
          onLoadAppVersion: widget.onLoadAppVersion,
          onOpenAppLink: widget.onOpenAppLink,
        );
  Widget _buildTabPager(BuildContext context, {required bool secondaryOpen}) {
    _tabPager = currentTabPager(_tabPager, _selectedIndex);
    return TabPager(
      controller: _tabPager,
      selectedIndex: _selectedIndex,
      enabled: widget.writeState.intent == null,
      itemCount: UiDestination.settings.index,
      onSelected: (index) => _selectTab(index, fromSwipe: true),
      itemBuilder: (context, index) => UiRetainedOffscreenSlot(
        active: !secondaryOpen && index == _selectedIndex,
        builder: (context) => _buildTabPage(context, index),
      ),
    );
  }

  Widget _buildAgendaTab() => _courseEntries(
    widget.agenda.term,
    AgendaView(
      signedIn: widget.user != null || widget.cacheAccountId != null,
      service: widget.agenda.service,
      syncScopeKey: widget.routePolicy,
      scopeKey: (widget.cacheAccountId, widget.routePolicy),
      projectionKey: (
        widget.readCacheEpoch,
        widget.businessCacheEpoch,
        widget.agendaEpoch,
      ),
      route: agendaRoute(
        widget.routePolicy,
        widget.activeRoutes,
        schoolRoute: widget.agendaSchoolRoute,
      ),
      term: widget.agenda.term,
      reminder: featureAudience(FeatureId.ygdk).matches(_accountScope)
          ? _effectiveReminder ?? const YgdkReminderSettings(enabled: false)
          : const YgdkReminderSettings(enabled: false),
      onOpenSchool: _openHomeNavigation,
      onChanged: widget.agenda.onChanged,
      onSaveFile: widget.agenda.saveFile,
      display: AgendaDisplayOptions(
        todoRequest: _agendaTodoRequest,
        initialDate: _takeAgendaDate(),
        dateRequest: _widgetDateRequest,
        visible:
            _selectedIndex == UiDestination.agenda.index &&
            _openedFeature == null &&
            _utilityPage == null &&
            _hubPage == null,
        agendaClock: widget.homeClock,
      ),
      school: AgendaSchoolOptions(
        prepareSync: widget.agenda.prepareSync,
        failure: widget.agenda.failure,
        signinSnapshot: widget.snapshots[FeatureId.signin],
        signinAccess: widget.signinAccess,
        onRefreshSchool: () => _joinRefresh('home-core', widget.onRefresh),
        onImportSchedule: _importAgendaSchedule,
        onEnsureSchedule: widget.connecting
            ? null
            : widget.agenda.ensureSchedule,
      ),
    ),
  );

  Widget _buildTabPage(BuildContext context, int index) => switch (index) {
    0 => _buildHomeTab(context),
    2 => _buildAgendaTab(),
    1 => _buildStudyRoot(),
    3 => _buildCampusTab(context),
    4 => PullToRefresh(
      onRefresh: () => _pull(_refreshCampusAccount),
      enabled:
          widget.campusAccountService != null &&
          widget.writeState.intent == null,
      child: MeView(
        onOpenBhpan: () => _openUtility('云盘'),
        onOpenLibraryLoans: widget.readLibraryLoans == null
            ? null
            : () => _openUtility('当前借阅'),
        user: widget.user,
        overview: _campusOverview,
        showShortcuts: MediaQuery.sizeOf(context).width < 600,
        onOpenProfile: () => _openUtility('我的资料'),
        onOpenSettings: () => _openUtility(UiDestination.settings.label),
        onOpenAbout: () => _openUtility('关于'),
        onLogout: _logout,
      ),
    ),
    _ => _buildProfile(),
  };

  Widget _buildHomeTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    return HomeShortcutsScope(
      savedRaw: _places[UiPlaceKeys.homeShortcuts],
      available: buildHomeShortcutOptions(
        scope: scope,
        onFeatureTap: _openFeatureList,
        onOpenUtility: _openUtility,
        hasCloudPrint: widget.cloudPrintService != null,
        hasFinance: widget.financeService != null,
        hasHealthCloud: widget.healthCloudRead != null,
      ),
      onSaveRaw: _saveHomeShortcuts,
      child: HomeView(
        onVisibilityChanged: widget.onHomeVisibilityChanged,
        key: _homeKey,
        onPullRefresh: _pull,
        homeClock: widget.homeClock,
        recentFeatures: _recentFeatures,
        state:
            widget.homeState ??
            uiDefaultHomeState(widget.homeClock, widget.snapshots),
        visible:
            _openedFeature == null &&
            _utilityPage == null &&
            _hubPage == null &&
            _selectedIndex == 0 &&
            widget.writeState.intent == null,
        onTodoTap: _openHomeTodo,
        onViewAllTodos: _openAgenda,
        writeReadbackNotice:
            widget.writeReadbacks.isEmpty && widget.writeReadbackError == null
            ? null
            : WriteReadbackNotice(
                key: ValueKey(
                  '${widget.cacheAccountId}:${widget.readCacheEpoch}',
                ),
                hints: widget.writeReadbacks,
                error: widget.writeReadbackError,
                onDismiss: widget.onDismissWriteReadback,
                onOpenLibraryLoans: widget.readLibraryLoans == null
                    ? null
                    : () => _openUtility('当前借阅'),
                onRefresh: widget.onRefreshWriteReadbacks,
                onOpenFeature: (feature) {
                  _changeNavigation(
                    () => _openedFeature = feature,
                    openedFeature: feature.wireName,
                  );
                  _recordFeatureVisit(feature);
                },
              ),
        appNotices: widget.appNotices,
        gradeScoreNotice: widget.gradesAccess.scoreNotice,
        gradeCheckRoute: widget.gradesAccess.checkRoute,
        onOpenGradeNotice: _openGradeNotice,
        onDismissGradeNotice: widget.gradesAccess.consumeNotice,
        signinAccess: widget.signinAccess,
        onObserveProgress: _observeHomeProgress,
        onFeatureTap: _openFeatureList,
        onRetryFeature: widget.onRetryHomeSource ?? widget.onRetryFeature,
        onRefresh: () =>
            _joinRefresh('home', widget.onRefreshHome ?? widget.onRefresh),
      ),
    );
  }

  Widget _buildCampusTab(BuildContext context) => uiBuildCampusTab(
    scope: AccountScopeScope.effectiveScopeOf(context),
    homeState: widget.homeState,
    snapshots: widget.snapshots,
    onFeatureTap: _openFeatureList,
    onRetryFeature: widget.onRetryFeature,
    onOpenUtility: _openUtility,
    services: (
      cloudPrint: widget.cloudPrintService != null,
      finance: widget.financeService != null,
      healthCloud: widget.healthCloudRead != null,
    ),
  );

  Widget _buildProfile() => ProfileView(
    cacheAccountId: widget.cacheAccountId,
    canClearBusinessCache: widget.canClearBusinessCache,
    onReadCacheUsage: widget.onReadCacheUsage,
    onClearBusinessCache: widget.onClearBusinessCache,
    settingsOnly:
        _utilityPage == '设置' ||
        (_utilityPage == null &&
            _selectedIndex == UiDestination.settings.index),
    onOpenProfile: () => _selectTab(UiDestination.me.index),
    onOpenAbout: () => _openUtility('关于'),
    user: widget.user,
    routePolicy: widget.routePolicy,
    appService: widget.appService,
    onRoutePolicyChanged: widget.onRoutePolicyChanged,
    onLogout: _logout,
    onLogoutAndClearAccount: widget.onLogoutAndClearAccount,
    activeRoutes: widget.activeRoutes,
    onReadDiagnostics: widget.onReadDiagnostics,
    appearance: widget.appearance,
  );
  Widget _buildRailContent(BuildContext context) => uiShellRail(
    context,
    selectedIndex: _selectedIndex,
    utilityPage: _utilityPage,
    featureOpen: _openedFeature != null,
    leading: (extended) => uiRailIdentity(
      context,
      extended,
      user: widget.user,
      // “我的资料”是“我的”的下一级，打开时身份区保持高亮。
      selected:
          _selectedIndex == UiDestination.me.index &&
          (_utilityPage == null || _utilityPage == '我的资料'),
      onTap: () => _selectTab(UiDestination.me.index),
    ),
    onSelectTab: _selectTab,
    onOpenAbout: () => _openUtility('关于'),
  );

  Future<void> _logout() async {
    if (widget.writeState.intent != null) return;
    await widget.onLogout();
  }

  Future<void> _joinRefresh(Object key, Future<void> Function() action) =>
      joinUiRefresh(_refreshes, key, action);

  /// 标题栏按钮与快捷键走首页自身的刷新，补充来源一起重读。
  Future<void> _refreshHome() =>
      _joinRefresh('home', widget.onRefreshHome ?? widget.onRefresh);

  Future<void> _importAgendaSchedule() => importAgendaSchedule(
    context,
    widget.agenda.term,
    widget.scheduleAccess.onSave,
    () => _openFeatureList(FeatureId.schedule),
    (save) => _joinRefresh('agenda-semester', save),
  );

  Future<void> _refreshFeature(FeatureId feature) =>
      _joinRefresh(feature, () async {
        final page = _readPageKeys[feature]?.currentState;
        if (feature == FeatureId.cgyy &&
            page?.currentFrame.query?.view == FeatureQueryView.cgyyLockCode) {
          _refreshLockDisplay();
        } else if (feature == FeatureId.schedule &&
            widget.scheduleAccess.onSave != null &&
            (page?.currentFrame.query?.term?.trim().isNotEmpty ?? false)) {
          await widget.scheduleAccess.onSave!(page!.currentFrame.query!.term!);
        } else {
          await page?.refreshCurrent();
        }
      });
}
