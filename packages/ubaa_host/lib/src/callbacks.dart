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
      courseHub: _courseHub,
      onNeedCourseHub: _courseHub.ensureLoaded,
      onLeaveCourseHub: _courseHub.leave,
      onRefreshCourseHub: _courseHub.refresh,
      onSetJudgeLink: _courseHub.setJudgeLink,
      agendaSchoolRoute: _controller.currentAgendaRoute,
      agenda: _features.agendaAccess,
      placePreferences: _places.values,
      onSavePlacePreference: ownerBundle.onSavePlacePreference,
      ihomeService: _controller.ihomeService,
      healthCloudRead: _controller.healthCloudRead,
      financeService: _controller.financeService,
      campusAccountService: _controller.campusAccountService,
      bhpanService: _controller.bhpanService,
      assignmentAccess: _features.assignmentAccess,
      cloudPrintService: _features.cloudPrintAccess,
      onPickBhpanFile: widget.bhpanFilePicker.pick,
      onPickBhpanDownload: widget.bhpanFileSaver.select,
      onBhpanDeliveryFailure: _controller.recordBhpanDeliveryFailure,
      onPreviewBhpanFile: widget.bhpanFilePreviewer.isAvailable
          ? widget.bhpanFilePreviewer.select
          : null,
      connectionStatus: _features.connectionStatus,
      connecting:
          _controller.usesLocalRecovery &&
          (_controller.sessionRecoveryStatus == SessionRecoveryStatus.idle ||
              _controller.sessionRecoveryStatus ==
                  SessionRecoveryStatus.restoring),
      writeReadbacks: _controller.writeReadbacks,
      writeReadbackError: _controller.writeReadbackError,
      onRefreshWriteReadbacks: _controller.refreshWriteReadbacks,
      onDismissWriteReadback: _controller.canClearBusinessCache
          ? _controller.dismissWriteReadback
          : null,
      onReconnect: _callbackCache.resolveReconnect(
        () => unawaited(_controller.recoverSession()),
      ),
      onCompleteLogin:
          _controller.sessionRecoveryStatus == SessionRecoveryStatus.needsLogin
          ? _login!.showInPlaceLogin
          : null,
      onLoadAppVersion: appInfo.loadVersion,
      onOpenAppLink: appInfo.openLink,
      readLibraryLoans: _controller.canReadLibraryLoans
          ? _controller.readLibraryLoans
          : null,
      pendingLibraryLoans: _controller.writeCoordinator.pendingLibraryLoanIds,
      onRecheckLibraryLoan: _controller.writeCoordinator.recheckLibraryLoan,
      readCacheEpoch: _controller.readCacheEpoch,
      businessCacheEpoch: _controller.businessCacheEpoch,
      localPreferencesRevision: _preferenceRevision,
      cacheAccountId: _controller.cacheAccountId,
      canClearBusinessCache: _controller.canClearBusinessCache,
      onReadCacheUsage: _callbackCache.resolveReadCacheUsage(
        (id) => _controller.cacheUsage(accountId: id),
      ),
      onClearBusinessCache: _widgets!.clearCacheAndWidgets,
      examAccess: _features.examAccess,
      scheduleAccess: _features.scheduleAccess,
      gradesAccess: _features.gradesAccess,
      appearance: appearance,
      user: _controller.displayUser,
      snapshots: _controller.snapshots,
      homeState: _controller.homeState,
      onHomeVisibilityChanged: _controller.setHomeVisible,
      onFeatureOpened: _controller.recordFeatureOpened,
      onRefreshHome: _controller.refreshHomePage,
      onRetryHomeSource: _controller.retryHomeSource,
      agendaEpoch: _controller.agendaProjectionEpoch,
      onLoadBykcFilters: ownerBundle.onLoadBykcFilters,
      onSaveBykcFilters: ownerBundle.onSaveBykcFilters,
      onLoadRecentFeatures: ownerBundle.onLoadRecentFeatures,
      onSaveRecentFeatures: ownerBundle.onSaveRecentFeatures,
      ygdkAccess: _features.ygdkAccess(localOwner),
      routePolicy: _controller.loginForm.routePolicy,
      activeRoutes: _controller.activeRoutes,
      onReadDiagnostics: _controller.exportDiagnostics,
      writeState: _controller.writeCoordinator.state,
      onRunWritePrepare: _controller.writeCoordinator.prepareForUi,
      onCancelWrite: _controller.writeCoordinator.cancelForUi,
      onConfirmWrite: _controller.writeCoordinator.confirmForUi,
      initialDestination: widget.initialDestination,
      appService: _popups!.controls,
      appNotices: _popups!.notices,
      onRefresh: _controller.refreshSchoolAgenda,
      onRetryFeature: _controller.retryFeature,
      cgyyAccess: _features.cgyyAccess(localOwner),
      onFeatureQuery: _callbackCache.resolveFeatureQuery(
        (feature, query) => _controller.refreshFeatureQuery(feature, query),
      ),
      onPrepareBykcWrite: _callbackCache.resolvePrepareBykcWrite(
        (operation, courseId) =>
            _controller.prepareBykcWrite(operation, courseId),
      ),
      onPrepareBykcSignWrite: _callbackCache.resolvePrepareBykcSignWrite(
        (action) => _controller.prepareBykcSignAction(
          action,
          locate: () => _features.locationProvider.currentLocation(),
        ),
      ),
      signinAccess: _features.signinAccess(localOwner),
      libbookAccess: _features.libbookAccess,
      onPrepareLibraryLoanRenewWrite: _controller.canPrepareLibraryLoanRenew
          ? _controller.prepareLibraryLoanRenew
          : null,
      evaluationAccess: _features.evaluationAccess,
      onDiscardWriteIntent: _controller.discardWriteIntent,
      onCommitWrite: _features.commitWrite,
      onLogout: ownerBundle.onLogout,
      onLogoutAndClearAccount: ownerBundle.onLogoutAndClearAccount,
      onRoutePolicyChanged: _callbackCache.resolveRoutePolicyChanged((value) {
        if (value == _controller.loginForm.routePolicy &&
            !_controller.hasQueuedRouteSelection)
          return;
        unawaited(_controller.setRoutePolicy(value));
      }),
    );
  }
}
