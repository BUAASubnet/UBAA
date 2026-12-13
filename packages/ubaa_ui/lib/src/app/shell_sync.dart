part of 'shell.dart';

extension UbaaShellSync on _UbaaMainShellState {
  CampusAccountOverview? get _campusOverview =>
      widget.campus.campusOverview?.value ?? _campusLoader.overview;
  bool get _onMeTab =>
      _utilityPage == null &&
      _openedFeature == null &&
      _selectedIndex == UiDestination.me.index;
  void _resetCampusAccount({bool keepContent = false}) => _campusLoader.bind(
    widget.campus.campusAccountService,
    keepContent: keepContent,
  );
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
      _campusLoader.ensure(online: !widget.session.connecting);

  Future<void> _loadCampusAccount() =>
      widget.session.connecting ? Future.value() : _campusLoader.refresh();

  Future<void> _refreshCampusAccount() =>
      _joinRefresh(UiDestination.me, _loadCampusAccount);

  Widget _buildSyncStatus(
    Future<void> Function()? refresh, {
    FeatureId? feature,
  }) => shellSyncStatus(
    context,
    state: (
      pulling: _pulling != 0,
      userRefreshing: feature != null
          ? _refreshes.containsKey(feature) ||
                _refreshes.containsKey((feature, 'retry'))
          : _utilityPage == null &&
                _refreshes.containsKey(UiDestination.values[_selectedIndex]),
      home: _effectiveHomeState,
      homeListenable: widget.home.homeStateListenable,
      homeActivity: widget.home.homeActivity,
      featureId: feature,
      canSaveSemester: widget.details.scheduleAccess.onSave != null,
      visiblePage: _visiblePage,
      snapshots: widget.reads.snapshots,
      snapshotListenables: widget.reads.snapshotListenables,
      showHome: feature == null && _utilityPage == null && _selectedIndex == 0,
      showCampus:
          feature == null &&
          _onMeTab &&
          (widget.campus.campusAccountService != null ||
              widget.campus.campusOverview != null),
      campus: _campusOverview,
      campusListenable: widget.campus.campusOverview,
    ),
    refresh: refresh,
    retrySource: widget.home.onRetryHomeSource ?? widget.reads.onRetryFeature,
  );
}
