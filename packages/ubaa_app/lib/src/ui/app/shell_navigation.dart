part of 'shell.dart';

extension UbaaShellNavigation on _UbaaMainShellState {
  UiDestination get _activeTab => _UbaaMainShellState._tabs[_selectedIndex];
  TabRouteObserver get _activeObserver => _tabObservers[_activeTab]!;
  NavigatorState? get _activeNavigator => _tabNavKeys[_activeTab]?.currentState;
  TabRouteInfo? get _activeRouteInfo => _activeObserver.topInfo;
  FeatureId? get _activeFeature => _wideAbout
      ? null
      : switch (_activeRouteInfo) {
          final FeatureRouteInfo info => info.feature,
          _ => null,
        };
  ShellUtility? get _activeUtility => _wideAbout
      ? ShellUtility.about
      : switch (_activeRouteInfo) {
          final UtilityRouteInfo info => info.utility,
          _ => null,
        };
  bool get _atActiveRoot => !_wideAbout && _activeObserver.depth.value <= 1;

  void _runOnTabNavigator(
    UiDestination tab,
    void Function(NavigatorState navigator) action,
  ) {
    final existing = _tabNavKeys[tab]?.currentState;
    if (existing != null) {
      action(existing);
      return;
    }
    final generation = _navigationGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _writeBusy || generation != _navigationGeneration) return;
      final navigator = _tabNavKeys[tab]?.currentState;
      if (navigator != null) action(navigator);
    });
  }

  void _applyNavNotifiers() {
    final nextBottomBar = !_wideAbout && _activeObserver.depth.value <= 1;
    final canReturnToHome =
        _onNegativeOneScreen ||
        _wideAbout ||
        _selectedIndex != UiDestination.home.index;
    final nextCanPop =
        !_writeBusy && !_activeObserver.canPop && !canReturnToHome;
    if (_bottomBarVisible.value != nextBottomBar) {
      _bottomBarVisible.value = nextBottomBar;
    }
    if (_rootCanPop.value != nextCanPop) {
      _rootCanPop.value = nextCanPop;
    }
    _navRevision.value = _navRevision.value + 1;
    _syncActiveRouteEffects();
  }

  void _syncNavNotifiers() {
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_navSyncScheduled) return;
      _navSyncScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _navSyncScheduled = false;
        if (mounted) _applyNavNotifiers();
      });
      return;
    }
    _applyNavNotifiers();
  }

  void _onRouteStackChanged() {
    if (!mounted) return;
    _syncNavNotifiers();
  }

  void _syncActiveRouteEffects() {
    final currentFeature = _activeFeature;
    if (_reportedFeature != currentFeature) {
      final previous = _reportedFeature;
      _reportedFeature = currentFeature;
      if (previous != null) _host.onFeatureExit?.call(previous);
      if (currentFeature != null) _host.onFeatureEnter?.call(currentFeature);
    }
    final currentMe = _onMeTab;
    if (_reportedMeVisible != currentMe) {
      _reportedMeVisible = currentMe;
      _host.onCampusVisibilityChanged?.call(currentMe);
    }
    final currentLoans = _activeUtility == ShellUtility.libraryLoans;
    if (_reportedLoansVisible != currentLoans) {
      _reportedLoansVisible = currentLoans;
      _host.onLoansVisibilityChanged?.call(currentLoans);
    }
    final currentHub = _hubVisible;
    if (_reportedHubVisible != currentHub) {
      _reportedHubVisible = currentHub;
      (currentHub ? _host.onEnterCourseHub : _host.onLeaveCourseHub)?.call();
    }
  }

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
    if (_onNegativeOneScreen) {
      final session = AssistantEntry.sessionOf(context);
      if (session?.blockExit == true) {
        final message = session?.active?.task?.inFlight == true
            ? '正在提交操作，请稍候'
            : '请先处理当前确认步骤';
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
        return;
      }
      _closeNegativeOneScreen();
      return;
    }
    _navigationGeneration++;
    _widgetAgendaDate = null;
    if (!_activeObserver.hasPopup &&
        _activeUtility == ShellUtility.bhpan &&
        _bhpanBack.handleBack()) {
      return;
    }
    final navigator = _activeNavigator;
    if (navigator != null && navigator.canPop()) {
      unawaited(navigator.maybePop());
      return;
    }
    if (_wideAbout) {
      _updateShell(() => _wideAbout = false);
      return;
    }
    if (_selectedIndex != UiDestination.home.index) {
      _selectTab(UiDestination.home.index);
    }
  }

  void _selectTab(int index, {DateTime? agendaDate}) {
    if (_writeBusy) return;
    _navigationGeneration++;
    _widgetAgendaDate = agendaDate;
    final targetTab = _UbaaMainShellState._tabs[index];
    final targetNav = _tabNavKeys[targetTab]?.currentState;
    if (targetNav != null && targetNav.canPop()) {
      targetNav.popUntil((route) => route.isFirst);
    }
    _updateShell(() {
      _selectedIndex = index;
      _wideAbout = false;
      _visitedTabs.add(targetTab);
    });
    if (index == UiDestination.me.index) _ensureCampusAccountLoaded();
  }

  DateTime? _takeAgendaDate() {
    if (_selectedIndex != UiDestination.agenda.index || !_atActiveRoot) {
      return null;
    }
    final date = _widgetAgendaDate;
    _widgetAgendaDate = null;
    return date;
  }

  void _openUtility(ShellUtility page) {
    if (_writeBusy) return;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    if (page == ShellUtility.settings && wide) {
      _selectTab(UiDestination.settings.index);
      return;
    }
    if (page == ShellUtility.about && wide) {
      _navigationGeneration++;
      _widgetAgendaDate = null;
      _updateShell(() => _wideAbout = true);
      return;
    }
    _navigationGeneration++;
    _widgetAgendaDate = null;
    if (_wideAbout) _updateShell(() => _wideAbout = false);
    final tab = _activeTab;
    _runOnTabNavigator(tab, (navigator) {
      if (_tabObservers[tab]?.topInfo case UtilityRouteInfo(
        :final utility,
      ) when utility == page) {
        return;
      }
      final wire = page.wireName;
      if (wire != null) _host.onFeatureOpened?.call(wire);
      unawaited(
        navigator.push(
          shellRoute<void>(
            context: navigator.context,
            settings: RouteSettings(
              name: 'utility:${page.name}',
              arguments: UtilityRouteInfo(page),
            ),
            builder: (routeContext) => _buildUtilityRoute(routeContext, page),
          ),
        ),
      );
    });
  }

  void _openHomeNavigation(
    FeatureReadNavigation target, {
    bool replaceTopFeature = false,
  }) {
    if (_writeBusy) return;
    _pushFeatureRoute(
      target.feature,
      initialQuery: target.query,
      forceInitialQuery: true,
      restoreDetailAsList: false,
      isRootRoute: false,
      fromHome: true,
      recordVisit: true,
      replaceTopFeature: replaceTopFeature,
    );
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
    if (_activeFeature case final feature?) {
      return () => _refreshFeature(feature, _currentFeatureController(feature));
    }
    if (_activeUtility == null && _selectedIndex == 0) return _refreshHome;
    if (_onMeTab && _host.campusAccountService != null) {
      return _refreshCampusAccount;
    }
    if (_activeUtility == null && _selectedIndex == UiDestination.study.index) {
      return _courseHubRefreshAction;
    }
    return null;
  }

  Widget _buildTabRootPane(BuildContext context, UiDestination tab) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final refreshAction = switch (tab) {
      UiDestination.home => _refreshHome,
      UiDestination.me when _host.campusAccountService != null =>
        _refreshCampusAccount,
      UiDestination.study => _courseHubRefreshAction,
      _ => null,
    };
    final rootTitle = tab == UiDestination.home ? '首页' : tab.label;
    final rootPane = uiShellPane(
      maxWidth: UbaaTheme.pageMaxWidth,
      wide: wide,
      header: tab == UiDestination.agenda
          ? null
          : _buildHeaderSpec(touchRefresh: touchRefresh).build(
              context,
              wide: wide,
              atRoot: true,
              feature: null,
              rootTitle: rootTitle,
              refreshAction: refreshAction,
              leading: tab == UiDestination.home
                  ? _buildHomeAssistantLeading(context, wide: wide)
                  : null,
            ),
      body: _buildTabPage(context, tab.index),
    );
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: wide
          ? rootPane
          : Column(
              children: [
                Expanded(
                  child: MediaQuery.removePadding(
                    context: context,
                    removeBottom: true,
                    child: rootPane,
                  ),
                ),
                MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  child: _withUpdateBadge(
                    (hasBadge) => uiShellBottomBar(
                      context,
                      selectedIndex: tab.index,
                      onSelectTab: _selectTab,
                      hasUpdateBadge: hasBadge,
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildWideAboutPane(BuildContext context, {required bool wide}) {
    final touchRefresh = uiIsTouchPlatform(context);
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: uiShellPane(
        maxWidth: UbaaTheme.pageMaxWidth,
        wide: wide,
        header: _buildHeaderSpec(touchRefresh: touchRefresh).build(
          context,
          wide: wide,
          atRoot: true,
          feature: null,
          rootTitle: ShellUtility.about.title,
          refreshAction: null,
        ),
        body: AboutView(
          loadVersion: _host.loadAppVersion,
          openLink: _host.openAppLink,
          updateControls: _host.appUpdate,
        ),
      ),
    );
  }

  UiShellHeaderSpec _buildHeaderSpec({
    required bool touchRefresh,
    ValueListenable<(FeatureSnapshot, String)?>? visiblePage,
    VoidCallback? goBack,
    VoidCallback? selectTerm,
  }) => UiShellHeaderSpec(
    visiblePage: visiblePage ?? _emptyVisiblePage,
    slots: _appBarSlot,
    goBack: goBack ?? _goBack,
    selectTerm: selectTerm ?? () {},
    connectionStatus: _host.connectionStatus,
    onReconnect: _host.onReconnect,
    onCompleteLogin: _host.onCompleteLogin,
    syncStatusBuilder: (feature, refresh) =>
        _buildSyncStatus(refresh, feature: feature, visiblePage: visiblePage),
    touchRefresh: touchRefresh,
  );

  static final _emptyVisiblePage = ValueNotifier<(FeatureSnapshot, String)?>(
    null,
  );

  Widget _buildUtilityRoute(BuildContext context, ShellUtility page) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final isBhpan = page == ShellUtility.bhpan;
    Widget buildPane(bool canPop) => PopScope<void>(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_writeBusy && isBhpan) _bhpanBack.handleBack();
      },
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: uiShellPane(
          maxWidth: UbaaTheme.pageMaxWidth,
          wide: wide,
          header:
              _buildHeaderSpec(
                touchRefresh: touchRefresh,
                goBack: () {
                  if (_writeBusy) return;
                  if (isBhpan && _bhpanBack.handleBack()) return;
                  Navigator.of(context).maybePop();
                },
              ).build(
                context,
                wide: wide,
                atRoot: false,
                feature: null,
                rootTitle: page.title,
                refreshAction: null,
              ),
          body: _buildUtilityBody(page),
        ),
      ),
    );
    return Builder(
      builder: (context) {
        _ShellEnvScope.depend(context);
        return isBhpan
            ? ListenableBuilder(
                listenable: _bhpanBack.revision,
                builder: (_, _) =>
                    buildPane(!_writeBusy && !_bhpanBack.hasInnerBack),
              )
            : buildPane(!_writeBusy);
      },
    );
  }

  Widget _buildUtilityBody(ShellUtility page) => page.isProfileSubpage
      ? _buildProfile(
          dataOnly: page == ShellUtility.dataPrivacy,
          settingsOnly: page == ShellUtility.settings,
        )
      : UiShellUtilityBody(
          page: page,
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
          repairAccess: _host.repairAccess,
          writesEnabled: _host.writesEnabled,
          healthCloudRead: _host.healthCloudRead,
          dormitoryRead: _host.dormitoryRead,
          financeService: _host.financeService,
          libraryLoans: UiLibraryLoansConfig(
            read: _host.readLibraryLoans,
            renew: _host.libraryLoanRenew == null || !_hasWriteCommands
                ? null
                : _startLibraryLoanRenewWrite,
          ),
          onLoadAppVersion: _host.loadAppVersion,
          onOpenAppLink: _host.openAppLink,
          appUpdate: _host.appUpdate,
        );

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
              _selectedIndex == UiDestination.agenda.index && _atActiveRoot,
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
    _ => _buildProfile(dataOnly: false, settingsOnly: true),
  };

  Widget _withUpdateBadge(Widget Function(bool hasBadge) builder) {
    final update = _host.appUpdate;
    if (update == null) return builder(false);
    return ListenableBuilder(
      listenable: update.listenable,
      builder: (_, _) => builder(update.state.hasAttentionBadge),
    );
  }

  Widget _buildMeView(BuildContext context, CampusAccountOverview? overview) =>
      _withUpdateBadge(
        (hasBadge) => MeView(
          onOpenBhpan: () => _openUtility(ShellUtility.bhpan),
          onOpenLibraryLoans: _host.readLibraryLoans == null
              ? null
              : () => _openUtility(ShellUtility.libraryLoans),
          user: _host.user,
          overview: overview,
          showShortcuts: MediaQuery.sizeOf(context).width < 600,
          hasUpdateBadge: hasBadge,
          onOpenSettings: () => _openUtility(ShellUtility.settings),
          onOpenAbout: () => _openUtility(ShellUtility.about),
          onLogout: _logout,
        ),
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
          _atActiveRoot &&
          _selectedIndex == 0 &&
          !_writeBusy &&
          !_onNegativeOneScreen,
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
          hasDormitory: _host.dormitoryRead != null,
          hasFinance: _host.financeService != null,
          hasHealthCloud: _host.healthCloudRead != null,
          hasRepair: _host.repairAccess != null,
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
        dormitory: _host.dormitoryRead != null,
        finance: _host.financeService != null,
        healthCloud: _host.healthCloudRead != null,
        repair: _host.repairAccess != null,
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

  ProfileView _buildProfile({
    required bool dataOnly,
    required bool settingsOnly,
  }) => ProfileView(
    dataOnly: dataOnly,
    cacheAccountId: _host.cacheAccountId,
    canClearBusinessCache: _host.canClearBusinessCache,
    onReadCacheUsage: _host.readCacheUsage,
    onClearBusinessCache: _host.clearBusinessCache,
    settingsOnly: settingsOnly,
    onOpenProfile: () => _selectTab(UiDestination.me.index),
    onOpenAbout: () => _openUtility(ShellUtility.about),
    user: _host.user,
    appService: _host.appService,
    onLogout: _logout,
    onLogoutAndClearAccount: _host.logoutAndClearAccount,
    onReadDiagnostics: _host.readDiagnostics,
    onResetNetworkRouting: _host.resetNetworkRouting,
    appearance: _host.appearance,
  );

  Widget _buildRailContent(BuildContext context) => _withUpdateBadge(
    (hasBadge) => uiShellRail(
      context,
      selectedIndex: _selectedIndex,
      utilityPage: _activeUtility,
      featureOpen: _activeFeature != null,
      hasUpdateBadge: hasBadge,
      leading: (extended) => uiRailIdentity(
        context,
        extended,
        user: _host.user,
        selected:
            _selectedIndex == UiDestination.me.index &&
            !_wideAbout &&
            _activeUtility == null,
        onTap: () => _selectTab(UiDestination.me.index),
      ),
      onSelectTab: _selectTab,
      onOpenAbout: () => _openUtility(ShellUtility.about),
    ),
  );

  Future<void> _logout() async {
    if (_writeBusy || _confirmingLogout) return;
    final accountBefore = _host.cacheAccountId;
    _confirmingLogout = true;
    final confirmed = await uiConfirmIrreversible(
      context,
      title: '退出登录？',
      message: '退出后会保留本机自建日程、偏好设置和已保存数据，下次可重新登录。',
      action: '退出登录',
      danger: true,
    );
    _confirmingLogout = false;
    if (!confirmed ||
        !mounted ||
        _writeBusy ||
        _host.cacheAccountId != accountBefore) {
      return;
    }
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
    FeatureId feature,
    FeatureFeedController? controller, {
    bool currentQueryOnly = false,
  }) => _joinRefresh(feature, () async {
    if (feature == FeatureId.cgyy &&
        controller?.query?.view == FeatureQueryView.cgyyLockCode) {
      _refreshLockDisplay();
    } else if (feature == FeatureId.schedule &&
        !currentQueryOnly &&
        _host.saveScheduleImport != null &&
        (controller?.query?.term?.trim().isNotEmpty ?? false) &&
        _host.scheduleImports[controller!.query!.term!]?.status ==
            ScheduleImportStatus.saved) {
      await _host.saveScheduleImport!(controller.query!.term!);
    } else {
      await controller?.refreshCurrent(
        onRetry: () => _host.retryFeature(feature),
        onQuery: _host.queryFeature == null
            ? null
            : (query) => _host.queryFeature!(feature, query),
      );
    }
  });

  void _openNegativeOneScreen() {
    if (!_negativeOneController.hasClients) return;
    AssistantEntry.prepareEntry(context);
    if (!_onNegativeOneScreen) {
      _updateShell(() => _onNegativeOneScreen = true);
    }
    unawaited(
      _negativeOneController.animateToPage(
        0,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _closeNegativeOneScreen() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_negativeOneController.hasClients) {
      if (_onNegativeOneScreen) {
        _updateShell(() => _onNegativeOneScreen = false);
      }
      return;
    }
    unawaited(
      _negativeOneController.animateToPage(
        1,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  void _jumpToMainShell() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_negativeOneController.hasClients) {
      _negativeOneController.jumpToPage(1);
    }
    if (_onNegativeOneScreen) {
      _updateShell(() => _onNegativeOneScreen = false);
    }
  }

  void _handleNegativeOnePageChanged(int page) {
    final entering = page == 0;
    if (entering) {
      if (!_onNegativeOneScreen) {
        AssistantEntry.prepareEntry(context);
      }
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
      unawaited(AssistantEntry.refreshAvailability(context));
    }
    if (_onNegativeOneScreen != entering) {
      _updateShell(() => _onNegativeOneScreen = entering);
    }
  }

  Widget? _buildHomeAssistantLeading(
    BuildContext context, {
    required bool wide,
  }) {
    final controls = AssistantControls.maybeOf(context);
    final enabled = AssistantEntry.isAvailable(context);
    if (controls == null && !enabled) return null;
    if (!enabled) {
      return IconButton(
        key: const ValueKey('home-assistant-entry'),
        tooltip: '开启 UBAA 助手',
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        icon: const Icon(Icons.auto_awesome_outlined),
        onPressed: () => AssistantControls.promptEnable(
          context,
          onEnabled: wide
              ? () => AssistantEntry.openChat(context)
              : _openNegativeOneScreen,
        ),
      );
    }
    final session = AssistantEntry.sessionOf(context);
    final open = wide
        ? () => AssistantEntry.openChat(context)
        : _openNegativeOneScreen;
    if (session == null) {
      return IconButton(
        key: const ValueKey('home-assistant-entry'),
        tooltip: '打开 UBAA 助手',
        icon: const Icon(Icons.auto_awesome_outlined),
        onPressed: open,
      );
    }
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final waiting = session.waitingForUser;
        final running = session.busy;
        final colors = Theme.of(context).colorScheme;
        final icon = running && !waiting
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Badge(
                isLabelVisible: waiting,
                backgroundColor: colors.primary,
                child: Icon(
                  Icons.auto_awesome_outlined,
                  color: waiting ? colors.primary : null,
                ),
              );
        return IconButton(
          key: const ValueKey('home-assistant-entry'),
          tooltip: '打开 UBAA 助手',
          icon: icon,
          onPressed: open,
        );
      },
    );
  }

  Widget _buildNegativeOnePager(BuildContext context, Widget mainShell) {
    final session = AssistantEntry.sessionOf(context);
    final listenable = session == null
        ? _navRevision
        : Listenable.merge([_navRevision, session]);
    return ListenableBuilder(
      listenable: listenable,
      child: mainShell,
      builder: (context, shellChild) {
        final canSwipe = _onNegativeOneScreen
            ? session?.blockExit != true
            : _selectedIndex == UiDestination.home.index &&
                  _atActiveRoot &&
                  !_writeBusy;
        return PageView(
          key: const ValueKey('home-negative-one-pager'),
          controller: _negativeOneController,
          physics: canSwipe
              ? const PageScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          onPageChanged: _handleNegativeOnePageChanged,
          children: [
            _buildNegativeOnePage(context),
            _KeepAlivePage(child: shellChild!),
          ],
        );
      },
    );
  }

  Widget _buildNegativeOnePage(BuildContext context) {
    final embedded = AssistantEntry.buildEmbeddedChat(
      context,
      onBack: _closeNegativeOneScreen,
      onNavigateLink: (link) {
        _jumpToMainShell();
        link.open();
      },
    );
    if (embedded != null) return embedded;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(false),
        titleSpacing: 4,
        leading: IconButton(
          tooltip: '返回首页',
          icon: const Icon(Icons.arrow_back),
          onPressed: _closeNegativeOneScreen,
        ),
        title: const Text('UBAA 助手'),
      ),
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.auto_awesome_outlined,
                  size: 48,
                  color: colors.primary,
                ),
                const SizedBox(height: 16),
                Text(
                  '尚未开启 UBAA 助手',
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  '开启后，可在首页右滑或点左上角随时提问、查询校园信息与办理常见事务。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: () => AssistantControls.promptEnable(
                    context,
                    onEnabled: _openNegativeOneScreen,
                  ),
                  icon: const Icon(Icons.auto_awesome),
                  label: const Text('开启 AI 助手'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
