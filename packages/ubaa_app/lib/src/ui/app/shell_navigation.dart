part of 'shell.dart';

extension UbaaShellNavigation on _UbaaMainShellState {
  UiDestination get _activeTab => _UbaaMainShellState._tabs[_selectedIndex];
  TabRouteObserver get _activeObserver => _tabObservers[_activeTab]!;
  NavigatorState? get _activeNavigator => _tabNavKeys[_activeTab]?.currentState;
  TabRouteInfo? get _activeRouteInfo => _activeObserver.topInfo;
  FeatureId? get _activeFeature => switch (_activeRouteInfo) {
    final FeatureRouteInfo info => info.feature,
    _ => null,
  };
  ShellUtility? get _activeUtility => switch (_activeRouteInfo) {
    final UtilityRouteInfo info => info.utility,
    _ => null,
  };
  bool get _atActiveRoot => _activeObserver.depth.value <= 1;

  ShellUtility? _wideUtilityForTab(UiDestination tab) => switch (tab) {
    UiDestination.settings => ShellUtility.settings,
    UiDestination.about => ShellUtility.about,
    _ => null,
  };

  UiDestination? _wideTabForUtility(ShellUtility utility) => switch (utility) {
    ShellUtility.settings => UiDestination.settings,
    ShellUtility.about => UiDestination.about,
    _ => null,
  };

  ShellUtility? _demotableWideUtility() {
    if (!_shellRouteCurrent ||
        _activeObserver.depth.value != 1 ||
        _activeObserver.hasPopup) {
      return null;
    }
    return _wideUtilityForTab(_activeTab);
  }

  ({Route<dynamic> route, UiDestination targetTab})? _promotableWideUtility() {
    if (!_shellRouteCurrent ||
        _selectedIndex != UiDestination.me.index ||
        _activeObserver.depth.value < 2 ||
        _activeObserver.hasPopup) {
      return null;
    }
    final topRoute = _activeObserver.currentRoute;
    if (topRoute == null || topRoute.isFirst) return null;
    final targetTab = switch (topRoute.settings.arguments) {
      UtilityRouteInfo(:final utility) => _wideTabForUtility(utility),
      _ => null,
    };
    return targetTab == null ? null : (route: topRoute, targetTab: targetTab);
  }

  bool _needsBreakpointSync(bool wide) {
    if (_writeBusy) return false;
    return wide
        ? _promotableWideUtility() != null
        : _demotableWideUtility() != null;
  }

  void _syncWideUtilityLayout(bool wide) {
    if (_breakpointSyncScheduled || !_needsBreakpointSync(wide)) return;
    _breakpointSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _breakpointSyncScheduled = false;
      if (!mounted || _writeBusy) return;
      final currentWide = MediaQuery.sizeOf(context).width >= 600;
      if (!currentWide) {
        final utility = _demotableWideUtility();
        if (utility == null) return;
        _selectTab(UiDestination.me.index, ensureMeLoaded: false);
        _openUtility(utility);
        return;
      }
      final promotable = _promotableWideUtility();
      if (promotable == null) return;
      final meNav = _activeNavigator;
      _selectTab(promotable.targetTab.index);
      meNav?.removeRoute(promotable.route);
    });
  }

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
    final nextBottomBar = _activeObserver.depth.value <= 1;
    final canReturnToHome = _selectedIndex != UiDestination.home.index;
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
    if (mounted) {
      _syncWideUtilityLayout(MediaQuery.sizeOf(context).width >= 600);
    }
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
    _selectTab(UiDestination.agenda.index, agendaDate: date, popToRoot: true);
  }

  void _goBack() {
    if (_writeBusy) return;
    _navigationGeneration++;
    _widgetAgendaDate = null;
    final topRoute = _activeObserver.topRoute.value;
    if (!_activeObserver.hasPopup &&
        _activeUtility == ShellUtility.bhpan &&
        topRoute != null &&
        topRoute.settings.arguments is UtilityRouteInfo &&
        (_utilityBhpanBacks[topRoute]?.handleBack() ?? false)) {
      return;
    }
    final navigator = _activeNavigator;
    if (navigator != null && navigator.canPop()) {
      unawaited(navigator.maybePop());
      return;
    }
    if (_selectedIndex != UiDestination.home.index) {
      _selectTab(UiDestination.home.index);
    }
  }

  void _selectTab(
    int index, {
    DateTime? agendaDate,
    bool popToRoot = false,
    bool ensureMeLoaded = true,
  }) {
    if (_writeBusy) return;
    _navigationGeneration++;
    _widgetAgendaDate = agendaDate;
    final targetTab = _UbaaMainShellState._tabs[index];
    final reselectingActiveTab = index == _selectedIndex;
    if (popToRoot || reselectingActiveTab) {
      final targetNav = _tabNavKeys[targetTab]?.currentState;
      if (targetNav != null && targetNav.canPop()) {
        targetNav.popUntil((route) => route.isFirst);
      }
    }
    _updateShell(() {
      _selectedIndex = index;
      _visitedTabs.add(targetTab);
    });
    if (index == UiDestination.agenda.index && !reselectingActiveTab) {
      _host.onFeatureOpened?.call('agenda');
    }
    if (ensureMeLoaded && index == UiDestination.me.index) {
      _ensureCampusAccountLoaded();
    }
  }

  DateTime? _takeAgendaDate() {
    if (_selectedIndex != UiDestination.agenda.index || !_atActiveRoot) {
      return null;
    }
    final date = _widgetAgendaDate;
    _widgetAgendaDate = null;
    return date;
  }

  void _openBhpanFolder([List<String> path = const ['UBAA']]) {
    if (_writeBusy) return;
    _openUtility(ShellUtility.bhpan, bhpanInitialPath: path);
  }

  void _openUtility(
    ShellUtility page, {
    List<String> bhpanInitialPath = const [],
    bool forceRefresh = false,
    String? openUid,
  }) {
    if (_writeBusy) return;
    final launchNotifier = _utilityLaunchNotifier(page);
    int? launchedRequestId;
    if (forceRefresh || openUid != null) {
      final requestId = ++_utilityLaunchSeq;
      launchedRequestId = requestId;
      launchNotifier.value = UtilityLaunchRequest(
        id: requestId,
        forceRefresh: forceRefresh,
        openUid: openUid,
        onConsume: () {
          void clear() {
            if (mounted && launchNotifier.value?.id == requestId) {
              launchNotifier.value = null;
            }
          }

          if (WidgetsBinding.instance.schedulerPhase ==
              SchedulerPhase.persistentCallbacks) {
            WidgetsBinding.instance.addPostFrameCallback((_) => clear());
          } else {
            clear();
          }
        },
      );
    } else if (launchNotifier.value != null) {
      // 普通进入工具页前清除未被消费的旧启动请求，防止重放历史 openUid / forceRefresh。
      launchNotifier.value = null;
    }
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final wideTab = _wideTabForUtility(page);
    if (wide && wideTab != null) {
      _selectTab(wideTab.index);
      return;
    }
    _navigationGeneration++;
    _widgetAgendaDate = null;
    final tab = _activeTab;
    _runOnTabNavigator(tab, (navigator) {
      if (wideTab != null && MediaQuery.sizeOf(context).width >= 600) {
        _selectTab(wideTab.index);
        return;
      }
      if (_tabObservers[tab]?.topInfo case UtilityRouteInfo(
        :final utility,
      ) when utility == page) {
        // 已在目标工具页栈顶时不再空操作；若带 forceRefresh/openUid 则已通过 launchNotifier 派发，
        // 否则若仅请求 forceRefresh 且页面使用统一同步槽位则触发在线刷新。
        if (forceRefresh &&
            page != ShellUtility.mail &&
            page != ShellUtility.dormitory &&
            page != ShellUtility.libraryLoans) {
          final topRoute = _tabObservers[tab]?.topRoute.value;
          final key = topRoute == null ? null : _utilitySyncKeys[topRoute];
          final refresh = key == null
              ? null
              : _utilitySync.value[key]?.onRefresh;
          if (refresh != null) unawaited(refresh());
        }
        return;
      }
      final wire = page.wireName;
      if (wire != null) _host.onFeatureOpened?.call(wire);
      final routeScopeKey = Object();
      final bhpanBack = page == ShellUtility.bhpan ? BhpanBackHandle() : null;
      late final PageRoute<void> route;
      route = shellRoute<void>(
        context: navigator.context,
        settings: RouteSettings(
          name: 'utility:${page.name}',
          arguments: UtilityRouteInfo(page),
        ),
        builder: (routeContext) => _buildUtilityRoute(
          routeContext,
          page,
          route: route,
          syncScopeKey: routeScopeKey,
          bhpanBack: bhpanBack,
          bhpanInitialPath: bhpanInitialPath,
        ),
      );
      _utilitySyncKeys[route] = routeScopeKey;
      if (bhpanBack != null) _utilityBhpanBacks[route] = bhpanBack;
      unawaited(
        navigator.push(route).whenComplete(() {
          _utilitySyncKeys.remove(route);
          _utilityBhpanBacks.remove(route);
          if (mounted &&
              launchedRequestId != null &&
              launchNotifier.value?.id == launchedRequestId) {
            launchNotifier.value = null;
          }
        }),
      );
    });
  }

  void _openHomeNavigation(
    FeatureNavigationTarget target, {
    bool replaceTopFeature = false,
    bool forceRefresh = false,
  }) {
    if (_writeBusy) return;
    _pushFeatureRoute(
      target,
      fromHome: true,
      recordVisit: true,
      replaceTopFeature: replaceTopFeature,
      forceRefresh: forceRefresh,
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
      return () => _refreshFeature(feature);
    }
    if (_activeUtility case final page?) {
      if (_activeObserver.hasPopup) return null;
      final topRoute = _activeObserver.topRoute.value;
      if (topRoute == null) return null;
      if (topRoute.settings.arguments case UtilityRouteInfo(
        :final utility,
      ) when utility == page) {
        final key = _utilitySyncKeys[topRoute];
        if (key == null) return null;
        final state = _utilitySync.value[key];
        return state == null || state.busy ? null : state.onRefresh;
      }
      return null;
    }
    if (_hubVisible) return _courseHubRefreshAction;
    if (_selectedIndex == UiDestination.home.index) return _refreshHome;
    if (_onMeTab && _host.campusAccountService != null) {
      return _refreshCampusAccount;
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
    final showHeaderAssistant =
        !wide &&
        (tab == UiDestination.home ||
            tab == UiDestination.study ||
            tab == UiDestination.campus);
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
              trailingAction: showHeaderAssistant
                  ? AssistantEntry.headerButton(
                      context,
                      key: ValueKey('assistant-entry-${tab.name}'),
                    )
                  : null,
            ),
      body: _buildTabPage(context, tab),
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

  UiShellHeaderSpec _buildHeaderSpec({
    required bool touchRefresh,
    VoidCallback? goBack,
    Widget Function(Future<void> Function()? refresh)? syncStatusBuilder,
  }) => UiShellHeaderSpec(
    slots: _appBarSlot,
    goBack: goBack ?? _goBack,
    connectionStatus: _host.connectionStatus,
    onReconnect: _host.onReconnect,
    onCompleteLogin: _host.onCompleteLogin,
    syncStatusBuilder: syncStatusBuilder ?? _buildSyncStatus,
    touchRefresh: touchRefresh,
  );

  Widget _buildUtilityRoute(
    BuildContext context,
    ShellUtility page, {
    required Route<dynamic> route,
    required Object syncScopeKey,
    required BhpanBackHandle? bhpanBack,
    List<String> bhpanInitialPath = const [],
  }) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final touchRefresh = uiIsTouchPlatform(context);
    final isBhpan = bhpanBack != null;
    Widget buildPane(bool canPop) => PopScope<void>(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_writeBusy && isBhpan) bhpanBack.handleBack();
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
                  if (isBhpan && bhpanBack.handleBack()) return;
                  Navigator.of(context).maybePop();
                },
                syncStatusBuilder: (_) => _buildUtilitySyncStatus(
                  page,
                  syncKey: syncScopeKey,
                  touchRefresh: touchRefresh,
                ),
              ).build(
                context,
                wide: wide,
                atRoot: false,
                feature: null,
                rootTitle: page.title,
                refreshAction: null,
              ),
          body: _buildUtilityBody(
            page,
            bhpanBack: bhpanBack ?? _bhpanBack,
            bhpanInitialPath: bhpanInitialPath,
          ),
        ),
      ),
    );
    return _UtilityRouteHost(
      bhpanBack: bhpanBack,
      onDispose: () {
        _utilitySyncKeys.remove(route);
        _utilityBhpanBacks.remove(route);
        if (!mounted) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final next = {..._utilitySync.value};
          if (next.remove(syncScopeKey) != null) {
            _utilitySync.value = next;
          }
        });
      },
      child: UiUtilitySyncScope(
        slot: _utilitySync,
        isAlive: () => mounted,
        scopeKey: syncScopeKey,
        child: Builder(
          builder: (context) {
            _ShellEnvScope.depend(context);
            return isBhpan
                ? ListenableBuilder(
                    listenable: bhpanBack.revision,
                    builder: (_, _) =>
                        buildPane(!_writeBusy && !bhpanBack.hasInnerBack),
                  )
                : buildPane(!_writeBusy);
          },
        ),
      ),
    );
  }

  Widget _buildUtilityBody(
    ShellUtility page, {
    required BhpanBackHandle bhpanBack,
    List<String> bhpanInitialPath = const [],
  }) => page.isProfileSubpage
      ? _buildProfile(
          dataOnly: page == ShellUtility.dataPrivacy,
          settingsOnly: page == ShellUtility.settings,
        )
      : UiShellUtilityBody(
          page: page,
          scopeKey: _pageContentScope,
          connecting: _host.connecting,
          store: _host.store,
          bhpanBack: bhpanBack,
          bhpanInitialPath: bhpanInitialPath,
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
          mailAccess: _host.mailAccess,
          repairAccess: _repairAccess,
          writesEnabled: _host.writesEnabled,
          healthCloudRead: _host.healthCloudRead,
          dormitoryRead: _host.dormitoryRead,
          financeService: _host.financeService,
          libraryLoans: UiLibraryLoansConfig(
            read: _host.readLibraryLoans,
            renew: _host.libraryLoanRenew == null || !_hasWriteCommands
                ? null
                : _startLibraryLoanRenewWrite,
            slot: _host.store?.dynamicSlot<ReadResult<LibraryLoans>>(
              const LibraryLoansKey(),
            ),
          ),
          onLoadAppVersion: _host.loadAppVersion,
          onOpenAppLink: _host.openAppLink,
          appUpdate: _host.appUpdate,
          launchRequest: _utilityLaunchNotifier(page),
        );

  Widget _buildAgendaTab() {
    Widget buildWithLive(
      AgendaLiveState live,
      SlotState<ReadResult<List<SigninClass>>>? signinState, {
      required bool schoolRefreshing,
    }) => _courseEntries(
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
            ? _effectiveReminder ??
                  _reminderSettings ??
                  const YgdkReminderSettings(enabled: false)
            : const YgdkReminderSettings(enabled: false),
        onOpenSchool: _openHomeNavigation,
        onChanged: _host.agenda.onChanged,
        onSaveFile: _host.agenda.saveFile,
        systemCalendar: _host.agenda.systemCalendar,
        notificationsState: _host.notificationAccess?.state,
        onOpenNotifications: _host.notificationAccess == null
            ? null
            : () {
                final notify = _host.notificationAccess!;
                final cal = _host.agenda.systemCalendar;
                unawaited(
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (pageContext) => NotificationsSettingsPage(
                        access: notify,
                        systemCalendar: cal,
                        onOpenSystemCalendar: cal == null
                            ? null
                            : () => unawaited(
                                showUiSheet<void>(
                                  pageContext,
                                  builder: (_) => UiSheetBody(
                                    title: '系统日历同步',
                                    children: [
                                      AgendaSystemCalendarCard(
                                        access: cal,
                                        notificationsState: notify.state,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ),
                );
              },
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
          signinState: signinState,
          signin: _host.signin,
          schoolRefreshing: schoolRefreshing,
          onRefreshSchool: () => _joinRefresh('home-core', _host.refresh),
          onImportSchedule: _importAgendaSchedule,
          onEnsureSchedule: _host.connecting
              ? null
              : _host.agenda.ensureSchedule,
          takePreloadedSnapshot: _host.agenda.takePreloadedSnapshot,
        ),
      ),
    );

    Widget wrapRefresh(
      AgendaLiveState live,
      SlotState<ReadResult<List<SigninClass>>>? signinState,
    ) {
      final shellRefreshing =
          _refreshes.containsKey('home-core') ||
          _refreshes.containsKey(UiDestination.home);
      final activity = _host.homeActivity;
      if (activity != null) {
        return ValueListenableBuilder<SyncActivity>(
          valueListenable: activity,
          builder: (_, value, _) => buildWithLive(
            live,
            signinState,
            schoolRefreshing: shellRefreshing || value != SyncActivity.idle,
          ),
        );
      }
      final homeListenable = _host.homeStateListenable;
      if (homeListenable != null) {
        return ValueListenableBuilder<HomeState>(
          valueListenable: homeListenable,
          builder: (_, state, _) => buildWithLive(
            live,
            signinState,
            schoolRefreshing: shellRefreshing || state.busy,
          ),
        );
      }
      return buildWithLive(
        live,
        signinState,
        schoolRefreshing: shellRefreshing || (_host.homeState?.busy ?? false),
      );
    }

    Widget wrapSignin(AgendaLiveState live) {
      final signinSlot = _host.store?.signinToday;
      if (signinSlot == null) {
        return wrapRefresh(live, null);
      }
      return ValueListenableBuilder<SlotState<ReadResult<List<SigninClass>>>>(
        valueListenable: signinSlot,
        builder: (_, signinState, _) => wrapRefresh(live, signinState),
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

  Widget _buildTabPage(BuildContext context, UiDestination tab) =>
      switch (tab) {
        UiDestination.home => _buildHomeTab(context),
        UiDestination.study => _buildStudyRoot(),
        UiDestination.agenda => _buildAgendaTab(),
        UiDestination.campus => _buildCampusTab(context),
        UiDestination.me => PullToRefresh(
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
        UiDestination.settings => _buildProfile(
          dataOnly: false,
          settingsOnly: true,
        ),
        UiDestination.about => AboutView(
          loadVersion: _host.loadAppVersion,
          openLink: _host.openAppLink,
          updateControls: _host.appUpdate,
        ),
      };

  Widget _withUpdateBadge(Widget Function(bool hasBadge) builder) {
    final update = _host.appUpdate;
    if (update == null) return builder(false);
    return ListenableBuilder(
      listenable: update.listenable,
      builder: (_, _) => builder(update.state.hasAttentionBadge),
    );
  }

  String _meSettingsSubtitle() {
    final notify = _host.notificationAccess?.state.value;
    final cal = _host.agenda.systemCalendar?.state.value;
    final sync = _host.cloudSync?.value;
    final notifSupported =
        notify != null &&
        notify.supportedOnPlatform &&
        !notify.ephemeralDisabled &&
        !notify.capabilityProbeFailed;
    final notifPermissionMissing =
        notifSupported &&
        notify.enabled &&
        !notify.capabilities.permissionGranted &&
        !notify.calendarFallbackActive;
    if (notifPermissionMissing) return '通知权限未开启';
    if (notifSupported && notify.calendarFallbackActive) {
      final calDenied = cal?.phase == SystemCalendarSyncPhase.permissionDenied;
      final calReady = cal == null
          ? notify.calendarSyncEnabled
          : cal.settings.enabled &&
                !calDenied &&
                cal.phase != SystemCalendarSyncPhase.error &&
                cal.errorMessage == null;
      if (!calReady) {
        return calDenied ? '日历权限未开启' : '需开启系统日历同步';
      }
    }
    final syncHealth = sync != null ? summarizeCloudSync(sync) : null;
    if (syncHealth != null && syncHealth.needsAttention) {
      return '云盘同步待处理';
    }
    final notifActive = notifSupported && notify.enabled;
    final syncActive = sync != null && sync.masterEnabled;
    final syncLabel = !syncActive
        ? null
        : sync.busy
        ? '云盘同步中'
        : syncHealth!.pendingCount > 0 ||
              (syncHealth.hasUnverified && sync.lastSuccessfulSyncAt == null)
        ? '云盘待同步'
        : '云盘已同步';
    if (notifActive && syncLabel != null) return '提醒已开启 · $syncLabel';
    if (notifActive) return '提醒已开启';
    if (syncLabel != null) return syncLabel;
    return '提醒、云盘同步与外观';
  }

  Widget _buildMeView(BuildContext context, CampusAccountOverview? overview) {
    final listenables = <Listenable>[
      ?_host.notificationAccess?.state,
      ?_host.agenda.systemCalendar?.state,
      ?_host.cloudSync,
    ];
    Widget buildMe(bool hasBadge) => MeView(
      onOpenBhpan: () => _openUtility(ShellUtility.bhpan),
      onOpenLibraryLoans: _host.readLibraryLoans == null
          ? null
          : () => _openUtility(ShellUtility.libraryLoans),
      onOpenMail: () => _openUtility(ShellUtility.mail),
      user: _host.user,
      overview: overview,
      showShortcuts: MediaQuery.sizeOf(context).width < 600,
      hasUpdateBadge: hasBadge,
      settingsSubtitle: _meSettingsSubtitle(),
      onOpenSettings: () => _openUtility(ShellUtility.settings),
      onOpenAbout: () => _openUtility(ShellUtility.about),
      onLogout: _logout,
    );
    return _withUpdateBadge(
      (hasBadge) => listenables.isEmpty
          ? buildMe(hasBadge)
          : ListenableBuilder(
              listenable: Listenable.merge(listenables),
              builder: (_, _) => buildMe(hasBadge),
            ),
    );
  }

  Widget _buildHomeTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    Widget buildHome(HomeState state) => HomeView(
      onVisibilityChanged: _host.onHomeVisibilityChanged,
      key: _homeKey,
      onPullRefresh: _pull,
      homeClock: _host.homeClock,
      cloudSync: _host.cloudSync,
      notifications: _host.notificationAccess,
      mailBound: _host.mailAccess?.boundListenable,
      onOpenCloudSync: _host.cloudSync == null
          ? null
          : () => unawaited(
              CloudSyncScope.openPage(
                context,
                service: _host.cloudSync,
                bhpanService: _host.bhpanService,
                onOpenBhpanFolder: _host.bhpanService == null
                    ? null
                    : () => _openBhpanFolder(),
              ),
            ),
      recentFeatures: _recentFeatures,
      ygdkReminderEnabled: _effectiveReminder?.enabled ?? true,
      state: state,
      visible: _atActiveRoot && _selectedIndex == 0 && !_writeBusy,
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
        : buildHome(_host.homeState ?? uiDefaultHomeState(_host.homeClock));
  }

  Widget _buildCampusTab(BuildContext context) {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    Widget buildGrid(HomeState? homeState) => uiBuildCampusTab(
      scope: scope,
      homeState: homeState,
      onFeatureTap: _openFeatureList,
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
    user: _host.user,
    appService: _host.appService,
    onLogout: _logout,
    onLogoutAndClearAccount: _host.logoutAndClearAccount,
    onReadDiagnostics: _host.readDiagnostics,
    onResetNetworkRouting: _host.resetNetworkRouting,
    appearance: _host.appearance,
    cloudSync: _host.cloudSync,
    bhpanService: _host.bhpanService,
    onOpenBhpanFolder: _host.bhpanService == null
        ? null
        : () => _openBhpanFolder(),
    notifications: _host.notificationAccess,
    systemCalendar: _host.agenda.systemCalendar,
  );

  Widget _buildRailContent(BuildContext context) => _withUpdateBadge(
    (hasBadge) => uiShellRail(
      context,
      selectedIndex: _selectedIndex,
      hasUpdateBadge: hasBadge,
      leading: (extended) => uiRailIdentity(
        context,
        extended,
        user: _host.user,
        selected: _selectedIndex == UiDestination.me.index,
        onTap: () => _selectTab(UiDestination.me.index),
      ),
      assistant: (extended) => AssistantEntry.railButton(
        context,
        extended: extended,
        key: const ValueKey('assistant-entry-rail'),
      ),
      onSelectTab: _selectTab,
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
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await _host.logout();
    } on Object {
      if (messenger?.mounted == true) {
        UbaaFeedback.showOn(
          messenger!,
          '退出登录未完全完成，请重新核实本机状态',
          kind: UbaaFeedbackKind.error,
        );
      }
    }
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

  Future<void> _refreshFeature(FeatureId feature) => _joinRefresh(
    feature,
    _featureRefreshes[feature] ?? () => _host.retryFeature(feature),
  );
}
