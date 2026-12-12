part of 'ubaa_app_host.dart';

extension _UbaaAppHostCallbacks on _UbaaAppHostState {
  Widget _buildApplication() => MaterialApp(
    builder: (context, child) => UiDiagnosticsScope(
      openAppLink: _openAppLink,
      onLogin: _login?.showInPlaceLogin,
      issues: _readySession == null ? _startupIssues : _sessionIssues,
      exportReport: widget.diagnosticReportExporter.export,
      exportLabel: _readySession == null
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
    home: _readySession == null
        ? _buildStartupHome()
        : HostPhaseHome(
            session: _session,
            buildLogin: _login!.buildLoginView,
            buildShell: () => ListenableBuilder(
              listenable: _features.scheduleImports.state,
              builder: (_, _) => _buildMainShell(),
            ),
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
    final shell = UbaaMainShell(
      key: _shellKey,
      user: _session.user.value,
      initialDestination: widget.initialDestination,
      session: ShellSessionInputs(
        connecting: false,
        connectionStatus: _features.connectionStatus,
        onReconnect: _callbackCache.resolveReconnect(() {
          unawaited(_session.onForegroundResumed());
        }),
        onCompleteLogin: _session.needsInteraction.value != null
            ? _login!.showInPlaceLogin
            : null,
        onLogout: ownerBundle.onLogout,
        onLogoutAndClearAccount: ownerBundle.onLogoutAndClearAccount,
        onReadDiagnostics: _diagnostics.exportText,
        onResetNetworkRouting: _session.resetNetworkRouting,
      ),
      reads: _features.shellReads,
      write: _features.shellWrite,
      cache: ShellCacheInputs(
        readCacheEpoch: _session.accountGeneration,
        businessCacheEpoch:
            _session.accountGeneration + _bindings.businessCacheEpoch,
        localPreferencesRevision: _preferenceRevision,
        cacheAccountId: _session.localAccountId?.isNotEmpty == true
            ? _session.localAccountId
            : (localOwner.accountKey.isEmpty ? null : localOwner.accountKey),
        canClearBusinessCache: true,
        onReadCacheUsage: _callbackCache.resolveReadCacheUsage(
          (_) => _session.cacheUsage(),
        ),
        onClearBusinessCache: (id) async {
          final result = _bindings.clearBusinessCache(id);
          final values = await Future.wait<Object?>([
            result,
            _widgets?.revoke() ?? Future<void>.value(),
          ]);
          _updateStartup(() {});
          return values.first! as CacheClearOutcome;
        },
      ),
      home: ShellHomeInputs(
        homeState: _bindings.homeState.value,
        homeStateListenable: _bindings.homeState,
        homeActivity: _bindings.homeActivity,
        onRefreshHome: () async {
          if (_gradeWatch case final watch?) {
            unawaited(watch.check(forceRefresh: true));
          }
          await _features.refreshHome();
        },
        onRetryHomeSource: _bindings.refreshHomeSource,
        onHomeVisibilityChanged: _bindings.onHomeVisibilityChanged,
        onFeatureOpened: _recordFeatureOpened,
        onLoadRecentFeatures: ownerBundle.onLoadRecentFeatures,
        onSaveRecentFeatures: ownerBundle.onSaveRecentFeatures,
      ),
      files: _features.shellFiles,
      campus: _features.shellCampus,
      loans: _features.shellLoans,
      hub: _bindings.shellCourseHub,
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
    final assistant = _session.assistant;
    return assistant == null
        ? shell
        : AssistantEntry(
            key: ObjectKey(assistant),
            service: assistant,
            courseHub: () => _bindings.courseHub.value,
            links: () => _shellKey.currentState?.assistantLinks() ?? const [],
            child: shell,
          );
  }
}
