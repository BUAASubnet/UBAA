part of 'shell.dart';

extension UbaaShellSync on _UbaaMainShellState {
  CampusAccountOverview? get _campusOverview =>
      _host.campusOverview?.value ?? _campusLoader.overview;

  bool get _onMeTab =>
      !_wideAbout && _atActiveRoot && _selectedIndex == UiDestination.me.index;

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

  Widget _buildSyncStatus(
    Future<void> Function()? refresh, {
    FeatureId? feature,
    ValueListenable<(FeatureSnapshot, String)?>? visiblePage,
  }) => shellSyncStatus(
    context,
    state: (
      pulling: _pulling != 0,
      userRefreshing: feature != null
          ? _refreshes.containsKey(feature) ||
                _refreshes.containsKey((feature, 'retry'))
          : _activeUtility == null &&
                _refreshes.containsKey(UiDestination.values[_selectedIndex]),
      home: _effectiveHomeState,
      homeListenable: _host.homeStateListenable,
      homeActivity: _host.homeActivity,
      featureId: feature,
      canSaveSemester: _host.saveScheduleImport != null,
      visiblePage: visiblePage ?? UbaaShellNavigation._emptyVisiblePage,
      snapshots: _host.snapshots,
      snapshotListenables: _host.snapshotListenables,
      showHome:
          feature == null && _activeUtility == null && _selectedIndex == 0,
      showCampus:
          feature == null &&
          _onMeTab &&
          (_host.campusAccountService != null || _host.campusOverview != null),
      campus: _campusOverview,
      campusListenable: _host.campusOverview,
    ),
    refresh: refresh,
    retrySource: _host.onRetryHomeSource ?? _host.retryFeature,
  );
}
