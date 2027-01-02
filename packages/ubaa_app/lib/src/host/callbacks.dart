part of 'ubaa_app_host.dart';

extension _UbaaAppHostCallbacks on _UbaaAppHostState {
  Widget _buildApplication() => MaterialApp(
    builder: (context, child) => UbaaHostMediaScope(
      media: widget.media,
      child: UiDisplayPreferencesScope(
        adjustMidnightDeadline: _appearance.adjustMidnightDeadline,
        child: UiDiagnosticsScope(
          openAppLink: _openAppLink,
          onLogin: _login?.showInPlaceLogin,
          onErrorShown: _recorder.uiErrorShown,
          issues: _readySession == null ? _startupIssues : _sessionIssues,
          exportReport: widget.diagnosticReportExporter.export,
          exportLabel: _readySession == null
              ? (widget.diagnosticReportExporter.supportsSharing
                    ? '分享诊断报告'
                    : '保存诊断报告')
              : (widget.diagnosticReportExporter.supportsSharing
                    ? '分享完整诊断'
                    : '保存完整诊断'),
          child: _readySession == null
              ? child!
              : ValueListenableBuilder<AppPhase>(
                  valueListenable: _session.phase,
                  child: child,
                  builder: (_, phase, navigator) {
                    final auth = _session.authenticated;
                    if (auth == null || phase != AppPhase.home)
                      return navigator!;
                    return AuthenticatedHost(
                      key: ValueKey(auth.sessionId),
                      controller: _session,
                      gateway: _widgets,
                      systemCalendarGateway: _calendar,
                      notificationGateway: _notifications,
                      preferenceValues: _preferences,
                      inputs: HostFeatureInputs(
                        media: widget.media,
                        agendaFileSaver: widget.agendaFileSaver,
                        bhpanFilePicker: widget.bhpanFilePicker,
                        bhpanFileSaver: widget.bhpanFileSaver,
                        bhpanFilePreviewer: widget.bhpanFilePreviewer,
                        appInformation: widget.appInformation,
                        urlOpener: widget.urlOpener,
                        openExternalUrl: widget.openExternalUrl,
                      ),
                      login: _login!,
                      popups: _popups!,
                      appearance: UiAppearanceSettings(
                        themeMode: _appearance.themeMode,
                        accent: _appearance.accent,
                        onThemeModeChanged: _appearance.setThemeMode,
                        onAccentChanged: _appearance.setAccent,
                        adjustMidnightDeadline:
                            _appearance.adjustMidnightDeadline,
                        onAdjustMidnightDeadlineChanged:
                            _appearance.setAdjustMidnightDeadline,
                      ),
                      initialDestination: widget.initialDestination,
                      launch: (
                        channel: _launch,
                        takePending: _takePendingLaunch,
                      ),
                      onFeatureOpened: _recordFeatureOpened,
                      onGradeCheckComplete: widget.onGradeCheckComplete,
                      foregroundResumed: _foregroundResumed,
                      backgrounded: _backgrounded,
                      resumed: _appResumed,
                      session: auth,
                      navigator: navigator!,
                    );
                  },
                ),
        ),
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
            buildShell: () => Builder(builder: AuthenticatedHost.shellOf),
            splashShownAt: _splashShownAt,
            minimumSplashDuration: widget.minimumSplashDuration,
            splashTransitionDuration: widget.splashTransitionDuration,
          ),
  );
}
