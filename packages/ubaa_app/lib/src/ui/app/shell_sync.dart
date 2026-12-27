part of 'shell.dart';

extension UbaaShellSync on _UbaaMainShellState {
  CampusAccountOverview? get _campusOverview =>
      _host.campusOverview?.value ?? _campusLoader.overview;

  bool get _onMeTab =>
      _atActiveRoot && _selectedIndex == UiDestination.me.index;

  void _resetCampusAccount({bool keepContent = false}) =>
      _campusLoader.bind(_host.campusAccountService, keepContent: keepContent);

  void _afterCampusFrame(VoidCallback action) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) action();
      });

  void _updateCampusArea() {
    final scope = AccountScopeScope.effectiveScopeOf(context);
    final wasYgdkVisible = featureAudience(
      FeatureId.ygdk,
    ).matches(_accountScope);
    final isYgdkVisible = featureAudience(FeatureId.ygdk).matches(scope);
    _accountScope = scope;
    if (wasYgdkVisible != isYgdkVisible) {
      _afterCampusFrame(_publishReminder);
    }
    if (_campusLoader.bindCampus(scope.effectiveCampus, visible: _onMeTab)) {
      _afterCampusFrame(() => unawaited(_loadCampusAccount()));
    }
  }

  void _ensureCampusAccountLoaded() =>
      _campusLoader.ensure(online: !_host.connecting);

  Future<void> _loadCampusAccount() =>
      _host.connecting ? Future.value() : _campusLoader.refresh();

  Future<void> _refreshCampusAccount() =>
      _joinRefresh(UiDestination.me, _loadCampusAccount);

  Widget _buildUtilitySyncStatus(
    ShellUtility page, {
    required Object syncKey,
    required bool touchRefresh,
  }) {
    return ValueListenableBuilder<Map<Object, UiUtilitySyncState>>(
      valueListenable: _utilitySync,
      builder: (context, states, _) {
        final state = states[syncKey];
        return UiSyncStatus(
          key: ValueKey(('utility', page)),
          busy: state?.busy ?? false,
          updatedAt: state?.updatedAt,
          notice: state?.notice,
          onShowDetails: state?.onShowDetails,
          onRefresh: touchRefresh ? null : state?.onRefresh,
          refreshTooltip: state?.refreshTooltip ?? '刷新',
        );
      },
    );
  }

  Widget _buildSyncStatus(Future<void> Function()? refresh) => shellSyncStatus(
    context,
    state: (
      pulling: _pulling != 0,
      userRefreshing:
          _activeUtility == null &&
          _refreshes.containsKey(
            _activeRouteInfo is CourseHubRouteInfo
                ? UiDestination.study
                : UiDestination.values[_selectedIndex],
          ),
      home: _effectiveHomeState,
      homeListenable: _host.homeStateListenable,
      homeActivity: _host.homeActivity,
      showHome: _atActiveRoot && _selectedIndex == UiDestination.home.index,
      showCampus:
          _onMeTab &&
          (_host.campusAccountService != null || _host.campusOverview != null),
      campus: _campusOverview,
      campusListenable: _host.campusOverview,
    ),
    refresh: refresh,
    retrySource: _host.onRetryHomeSource ?? _host.retryFeature,
  );
}
