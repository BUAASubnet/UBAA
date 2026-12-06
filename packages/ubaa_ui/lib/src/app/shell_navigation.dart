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
    if (widget.write.writeState.intent != null) {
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
    if (widget.write.writeState.intent != null) return;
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
    _readDepths[target.feature] = 1;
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
      return widget.hub.onRefreshCourseHub;
    }
    if (_utilityPage == null && _selectedIndex == 0) return _refreshHome;
    if (_onMeTab && widget.campus.campusAccountService != null) {
      return _refreshCampusAccount;
    }
    if (_utilityPage == null && _selectedIndex == UiDestination.study.index) {
      return widget.hub.onRefreshCourseHub;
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
                  loadVersion: widget.app.onLoadAppVersion,
                  openLink: widget.app.onOpenAppLink,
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
    final ephemeralOpen =
        _hubPage != null ||
        (_utilityPage != null && !(wide && _utilityPage == '关于'));
    final persistentFeature = _openedFeature ?? _lastOpenedFeature;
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
        connectionStatus: widget.session.connectionStatus,
        onReconnect: widget.session.onReconnect,
        onCompleteLogin: widget.session.onCompleteLogin,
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
                  ? widget.hub.onRefreshCourseHub
                  : null,
              body: KeyedSubtree(
                key: ValueKey<Object>((
                  _accountGeneration,
                  _utilityPage,
                  _hubPage,
                  _courseKey,
                )),
                child: _utilityPage != null
                    ? _buildUtilityBody()
                    : _buildHubPage(),
              ),
            )
          : null,
      ephemeralKey: ephemeralOpen
          ? (_utilityPage, _hubPage, _courseKey)
          : null,
      ephemeralInnerBack: _utilityPage == '云盘'
          ? (
              listenable: _bhpanBack.revision,
              isBlocked: () => _bhpanBack.hasInnerBack,
            )
          : null,
      featureStack: UiFeatureStackSpec(
        accountGeneration: _accountGeneration,
        openedFeature: _openedFeature,
        persistentFeature: persistentFeature,
        visitedFeatures: _visitedFeatures.toList(growable: false),
        depthRevision: _depthRevision,
        readDepths: _readDepths,
        writeBusy: widget.write.writeState.intent != null,
        goBack: _goBack,
        onRefreshFeature: persistentFeature != null
            ? () => _refreshFeature(persistentFeature)
            : null,
        buildFeaturePage: _buildFeaturePage,
      ),
      onEdgeSwipeBack:
          touchRefresh &&
              secondaryOpen &&
              widget.write.writeState.intent == null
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
          connecting: widget.session.connecting,
          bhpanBack: _bhpanBack,
          bhpanAccess: BhpanAccess(
            service: widget.files.bhpanService,
            pickFile: widget.files.onPickBhpanFile,
            pickDownload: widget.files.onPickBhpanDownload,
            previewFile: widget.files.onPreviewBhpanFile,
            recordDeliveryFailure: widget.files.onBhpanDeliveryFailure,
            runWrite: _hasWriteCommands ? _runBhpanWrite : null,
          ),
          cloudPrintAccess: widget.files.cloudPrintService,
          ihomeService: widget.campus.ihomeService,
          healthCloudRead: widget.campus.healthCloudRead,
          financeService: widget.campus.financeService,
          libraryLoans: UiLibraryLoansConfig(
            read: widget.loans.readLibraryLoans,
            pending: widget.loans.pendingLibraryLoans,
            recheck: widget.loans.onRecheckLibraryLoan,
            renew:
                widget.loans.onPrepareLibraryLoanRenewWrite == null ||
                    !_hasWriteCommands
                ? null
                : _startLibraryLoanRenewWrite,
          ),
          onLoadAppVersion: widget.app.onLoadAppVersion,
          onOpenAppLink: widget.app.onOpenAppLink,
        );
  Widget _buildTabPager(BuildContext context, {required bool secondaryOpen}) {
    _tabPager = currentTabPager(_tabPager, _selectedIndex);
    return TabPager(
      controller: _tabPager,
      selectedIndex: _selectedIndex,
      enabled: widget.write.writeState.intent == null,
      itemCount: UiDestination.settings.index,
      onSelected: (index) => _selectTab(index, fromSwipe: true),
      itemBuilder: (context, index) => UiRetainedOffscreenSlot(
        active: !secondaryOpen && index == _selectedIndex,
        builder: (context) => _buildTabPage(context, index),
      ),
    );
  }

  Widget _buildAgendaTab() => _courseEntries(
    widget.details.agenda.term,
    AgendaView(
      signedIn: widget.user != null || widget.cache.cacheAccountId != null,
      service: widget.details.agenda.service,
      syncScopeKey: widget.session.routePolicy,
      scopeKey: (widget.cache.cacheAccountId, widget.session.routePolicy),
      projectionKey: (
        widget.cache.readCacheEpoch,
        widget.cache.businessCacheEpoch,
        widget.reads.agendaEpoch,
      ),
      route: agendaRoute(
        widget.session.routePolicy,
        widget.session.activeRoutes,
        schoolRoute: widget.reads.agendaSchoolRoute,
      ),
      term: widget.details.agenda.term,
      reminder: featureAudience(FeatureId.ygdk).matches(_accountScope)
          ? _effectiveReminder ?? const YgdkReminderSettings(enabled: false)
          : const YgdkReminderSettings(enabled: false),
      onOpenSchool: _openHomeNavigation,
      onChanged: widget.details.agenda.onChanged,
      onSaveFile: widget.details.agenda.saveFile,
      display: AgendaDisplayOptions(
        todoRequest: _agendaTodoRequest,
        initialDate: _takeAgendaDate(),
        dateRequest: _widgetDateRequest,
        visible:
            _selectedIndex == UiDestination.agenda.index &&
            _openedFeature == null &&
            _utilityPage == null &&
            _hubPage == null,
        agendaClock: widget.home.homeClock,
      ),
      school: AgendaSchoolOptions(
        prepareSync: widget.details.agenda.prepareSync,
        failure: widget.details.agenda.failure,
        signinSnapshot: widget.reads.snapshots[FeatureId.signin],
        signinAccess: widget.details.signinAccess,
        onRefreshSchool: () =>
            _joinRefresh('home-core', widget.reads.onRefresh),
        onImportSchedule: _importAgendaSchedule,
        onEnsureSchedule: widget.session.connecting
            ? null
            : widget.details.agenda.ensureSchedule,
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
          widget.campus.campusAccountService != null &&
          widget.write.writeState.intent == null,
      child: MeView(
        onOpenBhpan: () => _openUtility('云盘'),
        onOpenLibraryLoans: widget.loans.readLibraryLoans == null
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
        hasCloudPrint: widget.files.cloudPrintService != null,
        hasFinance: widget.campus.financeService != null,
        hasHealthCloud: widget.campus.healthCloudRead != null,
      ),
      onSaveRaw: _saveHomeShortcuts,
      child: HomeView(
        onVisibilityChanged: widget.home.onHomeVisibilityChanged,
        key: _homeKey,
        onPullRefresh: _pull,
        homeClock: widget.home.homeClock,
        recentFeatures: _recentFeatures,
        state:
            widget.home.homeState ??
            uiDefaultHomeState(widget.home.homeClock, widget.reads.snapshots),
        visible:
            _openedFeature == null &&
            _utilityPage == null &&
            _hubPage == null &&
            _selectedIndex == 0 &&
            widget.write.writeState.intent == null,
        onTodoTap: _openHomeTodo,
        onViewAllTodos: _openAgenda,
        writeReadbackNotice:
            widget.write.writeReadbacks.isEmpty &&
                widget.write.writeReadbackError == null
            ? null
            : WriteReadbackNotice(
                key: ValueKey(
                  '${widget.cache.cacheAccountId}:${widget.cache.readCacheEpoch}',
                ),
                hints: widget.write.writeReadbacks,
                error: widget.write.writeReadbackError,
                onDismiss: widget.write.onDismissWriteReadback,
                onOpenLibraryLoans: widget.loans.readLibraryLoans == null
                    ? null
                    : () => _openUtility('当前借阅'),
                onRefresh: widget.write.onRefreshWriteReadbacks,
                onOpenFeature: (feature) {
                  _changeNavigation(
                    () => _openedFeature = feature,
                    openedFeature: feature.wireName,
                  );
                  _recordFeatureVisit(feature);
                },
              ),
        appNotices: widget.app.appNotices,
        gradeScoreNotice: widget.details.gradesAccess.scoreNotice,
        gradeCheckRoute: widget.details.gradesAccess.checkRoute,
        onOpenGradeNotice: _openGradeNotice,
        onDismissGradeNotice: widget.details.gradesAccess.consumeNotice,
        signinAccess: widget.details.signinAccess,
        onObserveProgress: _observeHomeProgress,
        onFeatureTap: _openFeatureList,
        onRetryFeature:
            widget.home.onRetryHomeSource ?? widget.reads.onRetryFeature,
        onRefresh: () => _joinRefresh(
          'home',
          widget.home.onRefreshHome ?? widget.reads.onRefresh,
        ),
      ),
    );
  }

  Widget _buildCampusTab(BuildContext context) => uiBuildCampusTab(
    scope: AccountScopeScope.effectiveScopeOf(context),
    homeState: widget.home.homeState,
    snapshots: widget.reads.snapshots,
    onFeatureTap: _openFeatureList,
    onRetryFeature: widget.reads.onRetryFeature,
    onOpenUtility: _openUtility,
    services: (
      cloudPrint: widget.files.cloudPrintService != null,
      finance: widget.campus.financeService != null,
      healthCloud: widget.campus.healthCloudRead != null,
    ),
  );

  Widget _buildProfile() => ProfileView(
    cacheAccountId: widget.cache.cacheAccountId,
    canClearBusinessCache: widget.cache.canClearBusinessCache,
    onReadCacheUsage: widget.cache.onReadCacheUsage,
    onClearBusinessCache: widget.cache.onClearBusinessCache,
    settingsOnly:
        _utilityPage == '设置' ||
        (_utilityPage == null &&
            _selectedIndex == UiDestination.settings.index),
    onOpenProfile: () => _selectTab(UiDestination.me.index),
    onOpenAbout: () => _openUtility('关于'),
    user: widget.user,
    routePolicy: widget.session.routePolicy,
    appService: widget.app.appService,
    onRoutePolicyChanged: widget.session.onRoutePolicyChanged,
    onLogout: _logout,
    onLogoutAndClearAccount: widget.session.onLogoutAndClearAccount,
    activeRoutes: widget.session.activeRoutes,
    onReadDiagnostics: widget.session.onReadDiagnostics,
    appearance: widget.app.appearance,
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
    if (widget.write.writeState.intent != null) return;
    await widget.session.onLogout();
  }

  Future<void> _joinRefresh(Object key, Future<void> Function() action) =>
      joinUiRefresh(_refreshes, key, action);

  /// 标题栏按钮与快捷键走首页自身的刷新，补充来源一起重读。
  Future<void> _refreshHome() =>
      _joinRefresh('home', widget.home.onRefreshHome ?? widget.reads.onRefresh);

  Future<void> _importAgendaSchedule() => importAgendaSchedule(
    context,
    widget.details.agenda.term,
    widget.details.scheduleAccess.onSave,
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
            widget.details.scheduleAccess.onSave != null &&
            (page?.currentFrame.query?.term?.trim().isNotEmpty ?? false)) {
          await widget.details.scheduleAccess.onSave!(
            page!.currentFrame.query!.term!,
          );
        } else {
          await page?.refreshCurrent();
        }
      });
}
