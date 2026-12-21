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
    if (_onMeTab && _host.campusAccountService != null) {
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
      body: UiRetainedOffscreenSlot(
        active: !secondaryOpen,
        builder: (context) => wideAbout
            ? AboutView(
                loadVersion: _host.loadAppVersion,
                openLink: _host.openAppLink,
              )
            : _selectedIndex == UiDestination.settings.index
            ? _buildProfile()
            : wide
            ? _buildTabPage(context, _selectedIndex)
            : _buildTabPager(context, secondaryOpen: secondaryOpen),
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
      header: UiShellHeaderSpec(
        visiblePage: _visiblePage,
        slots: _appBarSlot,
        goBack: _goBack,
        selectTerm: () => _readPageKeys[FeatureId.schedule]?.currentState
            ?.selectScheduleTerm(),
        connectionStatus: _host.connectionStatus,
        onReconnect: _host.onReconnect,
        onCompleteLogin: _host.onCompleteLogin,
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
                key: ValueKey<Object>((_utilityPage, _hubPage, _courseKey)),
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

  Widget _buildUtilityBody() =>
      _utilityPage == '设置' || _utilityPage == '我的资料' || _utilityPage == '数据与隐私'
      ? _buildProfile()
      : UiShellUtilityBody(
          page: _utilityPage,
          scopeKey: _pageContentScope,
          connecting: _host.connecting,
          bhpanBack: _bhpanBack,
          bhpanAccess: BhpanAccess(
            service: _host.bhpanService,
            pickFile: _host.pickBhpanFile,
            pickDownload: _host.pickBhpanDownload,
            previewFile: _host.previewBhpanFile,
            recordDeliveryFailure: _host.recordBhpanDeliveryFailure,
            runWrite: _hasWriteCommands ? _runBhpanWrite : null,
          ),
          cloudPrintAccess: _host.cloudPrintService,
          ihomeService: _host.ihomeService,
          healthCloudRead: _host.healthCloudRead,
          financeService: _host.financeService,
          libraryLoans: UiLibraryLoansConfig(
            read: _host.readLibraryLoans,
            renew: _host.libraryLoanRenew == null || !_hasWriteCommands
                ? null
                : _startLibraryLoanRenewWrite,
          ),
          onLoadAppVersion: _host.loadAppVersion,
          onOpenAppLink: _host.openAppLink,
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
        signedIn: _host.user != null || _host.cacheAccountId != null,
        service: live.service,
        scopeKey: _host.cacheAccountId ?? '',
        projectionKey: (
          _host.readCacheEpoch,
          _host.businessCacheEpoch,
          _host.agendaEpoch,
          live.revision,
        ),
        term: live.term,
        reminder: featureAudience(FeatureId.ygdk).matches(_accountScope)
            ? _effectiveReminder ?? const YgdkReminderSettings(enabled: false)
            : const YgdkReminderSettings(enabled: false),
        onOpenSchool: _openHomeNavigation,
        onChanged: _host.agenda.onChanged,
        onSaveFile: _host.agenda.saveFile,
        display: AgendaDisplayOptions(
          todoRequest: _agendaTodoRequest,
          initialDate: _takeAgendaDate(),
          dateRequest: _widgetDateRequest,
          visible:
              _selectedIndex == UiDestination.agenda.index &&
              _openedFeature == null &&
              _utilityPage == null &&
              _hubPage == null,
          agendaClock: _host.homeClock,
        ),
        school: AgendaSchoolOptions(
          prepareSync: _host.agenda.prepareSync,
          failure: live.failure,
          signinSnapshot: signinSnapshot,
          signin: _host.signin,
          onRefreshSchool: () => _joinRefresh('home-core', _host.refresh),
          onImportSchedule: _importAgendaSchedule,
          onEnsureSchedule: _host.connecting
              ? null
              : _host.agenda.ensureSchedule,
        ),
      ),
    );

    Widget wrapSignin(AgendaLiveState live) {
      final signinListenable = _host.snapshotListenables[FeatureId.signin];
      if (signinListenable == null) {
        return buildWithLive(live, _host.snapshots[FeatureId.signin]);
      }
      return ValueListenableBuilder<FeatureSnapshot>(
        valueListenable: signinListenable,
        builder: (_, signinSnapshot, _) => buildWithLive(live, signinSnapshot),
      );
    }

    final liveListenable = _host.agenda.liveState;
    if (liveListenable == null) {
      return wrapSignin(
        AgendaLiveState(
          service: _host.agenda.service,
          failure: _host.agenda.failure,
          term: _host.agenda.term,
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
          (_host.campusAccountService != null ||
              _host.campusOverview != null) &&
          !_writeBusy,
      child: _host.campusOverview != null
          ? ValueListenableBuilder<CampusAccountOverview>(
              valueListenable: _host.campusOverview!,
              builder: (_, overview, _) => _buildMeView(context, overview),
            )
          : _buildMeView(context, _campusOverview),
    ),
    _ => _buildProfile(),
  };

  Widget _buildMeView(BuildContext context, CampusAccountOverview? overview) =>
      MeView(
        onOpenBhpan: () => _openUtility('云盘'),
        onOpenLibraryLoans: _host.readLibraryLoans == null
            ? null
            : () => _openUtility('当前借阅'),
        user: _host.user,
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
      onVisibilityChanged: _host.onHomeVisibilityChanged,
      key: _homeKey,
      onPullRefresh: _pull,
      homeClock: _host.homeClock,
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
      appNotices: _host.appNotices,
      gradeScoreNotice: _host.gradeScoreNotice,
      onOpenGradeNotice: _openGradeNotice,
      onDismissGradeNotice: _host.consumeGradeScoreNotice,
      signin: _host.signin,
      shortcuts: (
        savedRaw: _places[UiPlaceKeys.homeShortcuts],
        available: buildHomeShortcutOptions(
          scope: scope,
          onFeatureTap: _openFeatureList,
          onOpenUtility: _openUtility,
          hasCloudPrint: _host.cloudPrintService != null,
          hasFinance: _host.financeService != null,
          hasHealthCloud: _host.healthCloudRead != null,
        ),
        onSaveRaw: _saveHomeShortcuts,
      ),
      onObserveProgress: _observeHomeProgress,
      onFeatureTap: _openFeatureList,
      onRetryFeature: _host.onRetryHomeSource ?? _host.retryFeature,
      onRefresh: _refreshHome,
    );
    return _host.homeStateListenable != null
        ? ValueListenableBuilder<HomeState>(
            valueListenable: _host.homeStateListenable!,
            builder: (_, state, _) => buildHome(state),
          )
        : buildHome(
            _host.homeState ??
                uiDefaultHomeState(_host.homeClock, _host.snapshots),
          );
  }

  Widget _buildCampusTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    Widget buildGrid(HomeState? homeState) => uiBuildCampusTab(
      scope: scope,
      homeState: homeState,
      snapshots: _host.snapshots,
      onFeatureTap: _openFeatureList,
      onRetryFeature: _host.retryFeature,
      onOpenUtility: _openUtility,
      services: (
        cloudPrint: _host.cloudPrintService != null,
        finance: _host.financeService != null,
        healthCloud: _host.healthCloudRead != null,
      ),
    );
    if (_host.homeStateListenable != null) {
      return ValueListenableBuilder<HomeState>(
        valueListenable: _host.homeStateListenable!,
        builder: (_, state, _) => buildGrid(state),
      );
    }
    return buildGrid(_host.homeState);
  }

  ProfileView _buildProfile() => ProfileView(
    dataOnly: _utilityPage == '数据与隐私',
    cacheAccountId: _host.cacheAccountId,
    canClearBusinessCache: _host.canClearBusinessCache,
    onReadCacheUsage: _host.readCacheUsage,
    onClearBusinessCache: _host.clearBusinessCache,
    settingsOnly:
        _utilityPage == '设置' ||
        (_utilityPage == null &&
            _selectedIndex == UiDestination.settings.index),
    onOpenProfile: () => _selectTab(UiDestination.me.index),
    onOpenAbout: () => _openUtility('关于'),
    user: _host.user,
    appService: _host.appService,
    onLogout: _logout,
    onLogoutAndClearAccount: _host.logoutAndClearAccount,
    onReadDiagnostics: _host.readDiagnostics,
    onResetNetworkRouting: _host.resetNetworkRouting,
    appearance: _host.appearance,
  );
  Widget _buildRailContent(BuildContext context) => uiShellRail(
    context,
    selectedIndex: _selectedIndex,
    utilityPage: _utilityPage,
    featureOpen: _openedFeature != null,
    leading: (extended) => uiRailIdentity(
      context,
      extended,
      user: _host.user,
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
    await _host.logout();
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
  Future<void> _refreshHome() =>
      _joinRefresh(UiDestination.home, _host.onRefreshHome ?? _host.refresh);

  Future<void> _importAgendaSchedule() => importAgendaSchedule(
    context,
    _host.agenda.term,
    _host.saveScheduleImport,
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
        _host.saveScheduleImport != null &&
        (page?.currentFrame.query?.term?.trim().isNotEmpty ?? false) &&
        _host.scheduleImports[page!.currentFrame.query!.term!]?.status ==
            ScheduleImportStatus.saved) {
      await _host.saveScheduleImport!(page.currentFrame.query!.term!);
    } else {
      await page?.refreshCurrent();
    }
  });
}
