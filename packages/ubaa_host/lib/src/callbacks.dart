part of 'ubaa_app_host.dart';

extension _UbaaAppHostCallbacks on _UbaaAppHostState {
  Widget _buildApplication() => MaterialApp(
    builder: (context, child) => UiDiagnosticsScope(
      openFeedback: _openFeedbackCallback,
      exportReport: _exportReportCallback,
      exportLabel: _readyController == null
          ? (widget.diagnosticReportExporter.supportsSharing
                ? '分享诊断报告'
                : '保存诊断报告')
          : (widget.diagnosticReportExporter.supportsSharing
                ? '分享完整诊断'
                : '保存完整诊断'),
      child: ValueListenableBuilder<AccountScopeControls>(
        valueListenable: _accountScopeControls,
        child: child!,
        builder: (_, controls, child) =>
            AccountScopeScope(controls: controls, child: child!),
      ),
    ),
    title: 'UBAA',
    scaffoldMessengerKey: _messengerKey,
    navigatorKey: _navigatorKey,
    locale: UbaaTheme.locale,
    supportedLocales: UbaaTheme.supportedLocales,
    localizationsDelegates: UbaaTheme.localizationsDelegates,
    debugShowCheckedModeBanner: false,
    theme: UbaaTheme.light(accent: _appearance.accent),
    darkTheme: UbaaTheme.dark(accent: _appearance.accent),
    themeMode: _appearance.themeMode,
    home: _readyController == null
        ? _buildStartupHome()
        : HostPhaseHome(
            controller: _controller,
            gradeWatch: _gradeWatch,
            buildLogin: _login!.buildLoginView,
            buildShell: _buildMainShell,
          ),
  );

  Widget _buildMainShell() {
    _syncHomeFrameCallback();
    final ownerBundle = _features.ownerBundle();
    final localOwner = ownerBundle.owner;
    final appInfo = _features.appInfo;
    final appearance = _callbackCache.resolveAppearance(
      themeMode: _appearance.themeMode,
      accent: _appearance.accent,
      onThemeModeChanged: _appearance.setThemeMode,
      onAccentChanged: _appearance.setAccent,
    );
    return UbaaMainShell(
      key: _shellKey,
      user: _controller.displayUser,
      initialDestination: widget.initialDestination,
      session: ShellSessionInputs(
        routePolicy: _controller.loginForm.routePolicy,
        activeRoutes: _controller.activeRoutes,
        onRoutePolicyChanged: _callbackCache.resolveRoutePolicyChanged((value) {
          if (value == _controller.loginForm.routePolicy &&
              !_controller.hasQueuedRouteSelection) {
            return;
          }
          unawaited(_controller.setRoutePolicy(value));
        }),
        connecting:
            _controller.usesLocalRecovery &&
            (_controller.sessionRecoveryStatus == SessionRecoveryStatus.idle ||
                _controller.sessionRecoveryStatus ==
                    SessionRecoveryStatus.restoring),
        connectionStatus: _features.connectionStatus,
        onReconnect: _callbackCache.resolveReconnect(
          () => unawaited(_controller.recoverSession()),
        ),
        onCompleteLogin:
            _controller.sessionRecoveryStatus ==
                SessionRecoveryStatus.needsLogin
            ? _login!.showInPlaceLogin
            : null,
        onLogout: ownerBundle.onLogout,
        onLogoutAndClearAccount: ownerBundle.onLogoutAndClearAccount,
        onReadDiagnostics: _controller.exportDiagnostics,
      ),
      reads: _features.shellReads,
      write: _features.shellWrite,
      cache: ShellCacheInputs(
        readCacheEpoch: _controller.readCacheEpoch,
        businessCacheEpoch: _controller.businessCacheEpoch,
        localPreferencesRevision: _preferenceRevision,
        cacheAccountId: _controller.cacheAccountId,
        canClearBusinessCache: _controller.canClearBusinessCache,
        onReadCacheUsage: _callbackCache.resolveReadCacheUsage(
          (id) => _controller.cacheUsage(accountId: id),
        ),
        onClearBusinessCache: _widgets!.clearCacheAndWidgets,
      ),
      home: ShellHomeInputs(
        homeState: _controller.homeState,
        onHomeVisibilityChanged: _controller.setHomeVisible,
        onFeatureOpened: _controller.recordFeatureOpened,
        onRefreshHome: _controller.refreshHomePage,
        onRetryHomeSource: _controller.retryHomeSource,
        onLoadRecentFeatures: ownerBundle.onLoadRecentFeatures,
        onSaveRecentFeatures: ownerBundle.onSaveRecentFeatures,
      ),
      files: _features.shellFiles,
      campus: _features.shellCampus,
      loans: _features.shellLoans,
      hub: ShellCourseHubInputs(
        courseHub: _courseHub,
        onNeedCourseHub: _courseHub.ensureLoaded,
        onLeaveCourseHub: _courseHub.leave,
        onRefreshCourseHub: _courseHub.refresh,
        onSetJudgeLink: _courseHub.setJudgeLink,
      ),
      app: ShellAppInputs(
        appService: _popups!.controls,
        appNotices: _popups!.notices,
        onLoadAppVersion: appInfo.loadVersion,
        onOpenAppLink: appInfo.openLink,
        appearance: appearance,
      ),
      prefs: ShellPreferenceInputs(
        placePreferences: _places.values,
        onSavePlacePreference: ownerBundle.onSavePlacePreference,
        onLoadBykcFilters: ownerBundle.onLoadBykcFilters,
        onSaveBykcFilters: ownerBundle.onSaveBykcFilters,
      ),
      details: _features.shellDetails(localOwner),
    );
  }
}
