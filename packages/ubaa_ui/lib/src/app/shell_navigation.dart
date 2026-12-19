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
    if (_writeBusy) return;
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
    if (_writeBusy) {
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
    if (_writeBusy) return;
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
        '宿舍查询' => 'dormitory',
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
    if (_utilityPage == null && _selectedIndex == 0) return _refreshHome;
    if (_onMeTab && widget.campus.campusAccountService != null) {
      return _refreshCampusAccount;
    }
    if (_utilityPage == null && _selectedIndex == UiDestination.study.index) {
      return _courseHubRefreshAction;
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
                  ? _courseHubRefreshAction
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
      ephemeralKey: ephemeralOpen ? (_utilityPage, _hubPage, _courseKey) : null,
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
        writeBusy: _writeBusy,
        goBack: _goBack,
        onRefreshFeature: persistentFeature != null
            ? () => _refreshFeature(persistentFeature)
            : null,
        buildFeaturePage: _buildFeaturePage,
      ),
      onEdgeSwipeBack: touchRefresh && secondaryOpen && !_writeBusy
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
          dormitoryService: widget.campus.dormitoryService,
          libraryLoans: UiLibraryLoansConfig(
            read: widget.loans.readLibraryLoans,
            renew: widget.loans.onLibraryLoanRenew == null || !_hasWriteCommands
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
      enabled: !_writeBusy,
      itemCount: UiDestination.settings.index,
      onSelected: (index) => _selectTab(index, fromSwipe: true),
      itemBuilder: (context, index) => UiRetainedOffscreenSlot(
        active: !secondaryOpen && index == _selectedIndex,
        builder: (context) => _buildTabPage(context, index),
      ),
    );
  }

  Widget _buildAgendaTab() {
    Widget buildWithLive(
      AgendaLiveState live,
      FeatureSnapshot? signinSnapshot,
    ) => _courseEntries(
      live.term,
      AgendaView(
        signedIn: widget.user != null || widget.cache.cacheAccountId != null,
        service: live.service,
        scopeKey: widget.cache.cacheAccountId ?? '',
        projectionKey: (
          widget.cache.readCacheEpoch,
          widget.cache.businessCacheEpoch,
          widget.reads.agendaEpoch,
          live.revision,
        ),
        term: live.term,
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
          failure: live.failure,
          signinSnapshot: signinSnapshot,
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

    Widget wrapSignin(AgendaLiveState live) {
      final signinListenable =
          widget.reads.snapshotListenables[FeatureId.signin];
      if (signinListenable == null) {
        return buildWithLive(live, widget.reads.snapshots[FeatureId.signin]);
      }
      return ValueListenableBuilder<FeatureSnapshot>(
        valueListenable: signinListenable,
        builder: (_, signinSnapshot, _) => buildWithLive(live, signinSnapshot),
      );
    }

    final liveListenable = widget.details.agenda.liveState;
    if (liveListenable == null) {
      return wrapSignin(
        AgendaLiveState(
          service: widget.details.agenda.service,
          failure: widget.details.agenda.failure,
          term: widget.details.agenda.term,
        ),
      );
    }
    return ValueListenableBuilder<AgendaLiveState>(
      valueListenable: liveListenable,
      builder: (_, live, _) => wrapSignin(live),
    );
  }

  Widget _buildTabPage(BuildContext context, int index) => switch (index) {
    0 => _buildHomeTab(context),
    2 => _buildAgendaTab(),
    1 => _buildStudyRoot(),
    3 => _buildCampusTab(context),
    4 => PullToRefresh(
      onRefresh: () => _pull(_refreshCampusAccount),
      enabled:
          (widget.campus.campusAccountService != null ||
              widget.campus.campusOverview != null) &&
          !_writeBusy,
      child: widget.campus.campusOverview != null
          ? ValueListenableBuilder<CampusAccountOverview>(
              valueListenable: widget.campus.campusOverview!,
              builder: (_, overview, _) => _buildMeView(context, overview),
            )
          : _buildMeView(context, _campusOverview),
    ),
    _ => _buildProfile(),
  };

  Widget _buildMeView(BuildContext context, CampusAccountOverview? overview) =>
      MeView(
        onOpenBhpan: () => _openUtility('云盘'),
        onOpenLibraryLoans: widget.loans.readLibraryLoans == null
            ? null
            : () => _openUtility('当前借阅'),
        user: widget.user,
        overview: overview,
        showShortcuts: MediaQuery.sizeOf(context).width < 600,
        onOpenProfile: () => _openUtility('我的资料'),
        onOpenSettings: () => _openUtility(UiDestination.settings.label),
        onOpenAbout: () => _openUtility('关于'),
        onLogout: _logout,
      );

  Widget _buildHomeTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    Widget buildHome(HomeState state) => HomeView(
      onVisibilityChanged: widget.home.onHomeVisibilityChanged,
      key: _homeKey,
      onPullRefresh: _pull,
      homeClock: widget.home.homeClock,
      recentFeatures: _recentFeatures,
      ygdkReminderEnabled: _effectiveReminder?.enabled ?? true,
      state: state,
      visible:
          _openedFeature == null &&
          _utilityPage == null &&
          _hubPage == null &&
          _selectedIndex == 0 &&
          !_writeBusy,
      onTodoTap: _openHomeTodo,
      onViewAllTodos: _openAgenda,
      appNotices: widget.app.appNotices,
      gradeScoreNotice: widget.details.gradesAccess.scoreNotice,
      onOpenGradeNotice: _openGradeNotice,
      onDismissGradeNotice: widget.details.gradesAccess.consumeNotice,
      signinAccess: widget.details.signinAccess,
      onObserveProgress: _observeHomeProgress,
      onFeatureTap: _openFeatureList,
      onRetryFeature:
          widget.home.onRetryHomeSource ?? widget.reads.onRetryFeature,
      onRefresh: _refreshHome,
    );
    return HomeShortcutsScope(
      savedRaw: _places[UiPlaceKeys.homeShortcuts],
      available: buildHomeShortcutOptions(
        scope: scope,
        onFeatureTap: _openFeatureList,
        onOpenUtility: _openUtility,
        hasCloudPrint: widget.files.cloudPrintService != null,
        hasFinance: widget.campus.financeService != null,
        hasDormitory: widget.campus.dormitoryService != null,
        hasHealthCloud: widget.campus.healthCloudRead != null,
      ),
      onSaveRaw: _saveHomeShortcuts,
      child: widget.home.homeStateListenable != null
          ? ValueListenableBuilder<HomeState>(
              valueListenable: widget.home.homeStateListenable!,
              builder: (_, state, _) => buildHome(state),
            )
          : buildHome(
              widget.home.homeState ??
                  uiDefaultHomeState(
                    widget.home.homeClock,
                    widget.reads.snapshots,
                  ),
            ),
    );
  }

  Widget _buildCampusTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    Widget buildGrid(HomeState? homeState) => uiBuildCampusTab(
      scope: scope,
      homeState: homeState,
      snapshots: widget.reads.snapshots,
      onFeatureTap: _openFeatureList,
      onRetryFeature: widget.reads.onRetryFeature,
      onOpenUtility: _openUtility,
      services: (
        cloudPrint: widget.files.cloudPrintService != null,
        finance: widget.campus.financeService != null,
        dormitory: widget.campus.dormitoryService != null,
        healthCloud: widget.campus.healthCloudRead != null,
      ),
    );
    if (widget.home.homeStateListenable != null) {
      return ValueListenableBuilder<HomeState>(
        valueListenable: widget.home.homeStateListenable!,
        builder: (_, state, _) => buildGrid(state),
      );
    }
    return buildGrid(widget.home.homeState);
  }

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
    appService: widget.app.appService,
    onLogout: _logout,
    onLogoutAndClearAccount: widget.session.onLogoutAndClearAccount,
    onReadDiagnostics: widget.session.onReadDiagnostics,
    onResetNetworkRouting: widget.session.onResetNetworkRouting,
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
    if (_writeBusy) return;
    await widget.session.onLogout();
  }

  Future<void> _joinRefresh(Object key, Future<void> Function() action) {
    if (_refreshes[key] case final pending?) return pending;
    final refresh = joinUiRefresh(_refreshes, key, action);
    if (mounted) _updateShell(() {});
    return refresh.whenComplete(() {
      if (mounted) _updateShell(() {});
    });
  }

  /// 标题栏按钮与快捷键走首页自身的刷新，补充来源一起重读。
  Future<void> _refreshHome() => _joinRefresh(
    UiDestination.home,
    widget.home.onRefreshHome ?? widget.reads.onRefresh,
  );

  Future<void> _importAgendaSchedule() => importAgendaSchedule(
    context,
    widget.details.agenda.term,
    widget.details.scheduleAccess.onSave,
    () => _openFeatureList(FeatureId.schedule),
    (save) => _joinRefresh('agenda-semester', save),
  );

  Future<void> _refreshFeature(
    FeatureId feature, {
    bool currentQueryOnly = false,
  }) => _joinRefresh(feature, () async {
    final page = _readPageKeys[feature]?.currentState;
    if (feature == FeatureId.cgyy &&
        page?.currentFrame.query?.view == FeatureQueryView.cgyyLockCode) {
      _refreshLockDisplay();
    } else if (feature == FeatureId.schedule &&
        !currentQueryOnly &&
        widget.details.scheduleAccess.onSave != null &&
        (page?.currentFrame.query?.term?.trim().isNotEmpty ?? false) &&
        widget
                .details
                .scheduleAccess
                .imports[page!.currentFrame.query!.term!]
                ?.status ==
            ScheduleImportStatus.saved) {
      await widget.details.scheduleAccess.onSave!(
        page.currentFrame.query!.term!,
      );
    } else {
      await page?.refreshCurrent();
    }
  });
}
