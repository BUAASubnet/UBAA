part of 'shell.dart';

extension UbaaShellSync on _UbaaMainShellState {
  CampusAccountOverview? get _campusOverview => _campusLoader.overview;
  bool get _onMeTab =>
      _utilityPage == null &&
      _openedFeature == null &&
      _selectedIndex == UiDestination.me.index;
  void _resetCampusAccount({bool keepContent = false}) =>
      _campusLoader.bind(widget.campusAccountService, keepContent: keepContent);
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
      _afterCampusFrame(() => unawaited(_refreshCampusAccount()));
    }
  }

  void _ensureCampusAccountLoaded() =>
      _campusLoader.ensure(online: !widget.connecting);

  Future<void> _refreshCampusAccount() =>
      widget.connecting ? Future.value() : _campusLoader.refresh();

  Widget _buildSyncStatus(
    Future<void> Function()? refresh, {
    FeatureId? feature,
  }) => shellSyncStatus(
    context,
    pageBusy: _pageBusy,
    state: (
      connecting: widget.connecting,
      pulling: _pulling != 0,
      home: widget.homeState,
      featureId: feature,
      canSaveSemester: widget.scheduleAccess.onSave != null,
      visiblePage: _visiblePage,
      snapshots: widget.snapshots,
      showHome: feature == null && _utilityPage == null && _selectedIndex == 0,
      showCampus:
          feature == null && _onMeTab && widget.campusAccountService != null,
      campus: _campusOverview,
    ),
    refresh: refresh,
  );
}
