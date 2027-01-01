part of 'ubaa_app_host.dart';

class _UbaaAppHostState extends State<UbaaAppHost> with WidgetsBindingObserver {
  late final DateTime _splashShownAt = widget.splashShownAt ?? clock.now();
  AppSession? _readySession;
  AppSession get _session => _readySession!;
  late HostStores _stores;
  late HostLocalDataStores _localStores;
  late final _preferences =
      widget.preferenceValues ??
      (_usesSyntheticBackend
          ? MemoryPreferenceValues()
          : PluginPreferenceValues());
  late final _diagnostics =
      widget.startupDiagnostics ?? newStartupDiagnostics(_preferences);
  late final _startupIssues = issueAccess(
    _diagnostics,
    widget.diagnosticReportExporter,
  );
  UiIssueAccess? _sessionIssues;
  ({UiError error, DiagnosticInitializationStage stage})? _startupFailure;
  int _startupGeneration = 0;
  void _updateStartup(VoidCallback update) {
    if (mounted) setState(update);
  }

  late final Future<bool> Function(AppLink) _openAppLink = (link) =>
      (widget.appInformation ?? SystemAppInformation()).open(link);
  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final _navigatorKey = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  bool get _usesSyntheticBackend =>
      widget.backend != null || widget.backendFactory != null;
  late final _appearance = HostAppearance(
    initialThemeMode: widget.initialThemeMode,
    initialAccent: widget.initialAccent,
    initialAdjustMidnightDeadline: widget.initialAdjustMidnightDeadline,
    nativeTheme: widget.nativeThemeSync ?? NativeThemeSync(),
    isDisposed: () => _disposed,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  HostHomeFeedback? _feedback;
  HostAppServiceSync? _appSync;
  Future<AppBootstrapBackend?> Function()? _retryOpen;
  HostLoginPresenter? _login;
  HostAppServicePopups? _popups;
  late final _launch =
      widget.widgetLaunchChannel ?? platformWidgetLaunchChannel();
  String? _pendingLaunch;

  String? _takePendingLaunch() {
    final pending = _pendingLaunch;
    _pendingLaunch = null;
    return pending;
  }

  void _listenForLaunch() {
    _launch?.listen((raw) async => _pendingLaunch = raw);
  }

  bool _disposed = false;
  final _backgrounded = ValueNotifier<bool>(false);
  bool get _wasBackgrounded => _backgrounded.value;
  DateTime? _backgroundedAt;
  int _resumeGeneration = 0;
  final _foregroundResumed = ValueNotifier<int>(0);
  final _appResumed = ValueNotifier<int>(0);
  ({bool privacyAccepted})? _pendingStartupBootstrap;
  DartCrashHandlers? _crashHandlers;
  late final _recorder =
      widget.startupRecorder ?? HostTelemetryRecorder(_diagnostics);
  LocalNetworkMonitor? _networkMonitor;
  bool _ownsNetworkMonitor = false;
  Stream<bool>? _networkChanges;
  StreamSubscription<bool>? _networkSubscription;
  void _disposeOwnedNetworkMonitor() {
    if (_ownsNetworkMonitor) {
      _networkMonitor?.dispose();
    }
    _ownsNetworkMonitor = false;
  }

  void _listenNetworkChanges() {
    _networkSubscription ??= _networkChanges?.listen((online) {
      _readySession?.onNetworkChanged(online);
      unawaited(_popups?.onNetworkChanged() ?? Future<void>.value());
    }, onError: (Object _) {});
  }

  void _stopNetworkChanges() {
    final subscription = _networkSubscription;
    _networkSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    _networkMonitor?.pause();
  }

  @override
  void initState() {
    super.initState();
    _crashHandlers =
        widget.startupHandlers ?? DartCrashHandlers.install(_recorder.crash);
    _listenForLaunch();
    _backgrounded.value = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.paused ||
      AppLifecycleState.hidden ||
      AppLifecycleState.detached => true,
      _ => false,
    };
    if (_wasBackgrounded) {
      _backgroundedAt = clock.now();
    }
    WidgetsBinding.instance.addObserver(this);
    if (widget.materialRecovery != null) {
      _diagnostics.recordMaterialRecovery(
        stage: DiagnosticInitializationStage.platformCapabilities,
      );
    }
    if (widget.startupDiagnostics == null) {
      unawaited(
        readDiagnosticVersion(
          _diagnostics,
          widget.appInformation ?? SystemAppInformation(),
          isCurrent: () => !_disposed,
        ),
      );
    }
    if (widget.backend case final backend?) {
      if (backend is LiveBridgeAdapter) {
        final appService = backend.appServiceOverride;
        _installBridge(
          backend,
          createSession: () => AppSession(
            telemetry: _recorder,
            diagnostics: _diagnostics,
            configDir: backend.configDirOverride ?? defaultConfigDirectory(),
            bridge: backend,
            localAccountStore: widget.localAccountStore,
            credentialVault: widget.credentialVault,
            appService: appService,
          ),
          appService: appService == null
              ? null
              : BridgeAppServiceBackend(appService),
        );
      } else {
        _installBridge(backend);
      }
    } else {
      unawaited(_openBackend());
    }
  }

  void _installPreferenceStores() {
    _stores = HostStores.resolve(
      preferences: _preferences,
      usePreferenceValues: widget.preferenceValues != null,
      synthetic: _usesSyntheticBackend,
      reminder: widget.reminderStore,
      systemCalendar: widget.systemCalendarStore,
      bykcFilter: widget.bykcFilterStore,
      cgyyDefaults: widget.cgyyDefaultsStore,
      recentFeature: widget.recentFeatureStore,
    );
    _appearance.attach(
      ThemePreferenceStore(values: _preferences),
      startupResolved: isStartupAppearanceResolved(_diagnostics),
    );
  }

  void _installBridge(
    BridgeAdapter adapter, {
    AppSession Function()? createSession,
    AppBootstrapBackend? appService,
  }) {
    _installPreferenceStores();
    _resumeGeneration++;
    _stopNetworkChanges();
    _disposeOwnedNetworkMonitor();
    if (widget.networkMonitor case final injected?) {
      _networkMonitor = injected;
      _ownsNetworkMonitor = false;
      _networkChanges = injected.changes;
    } else if (widget.networkChanges case final injected?) {
      _networkMonitor = null;
      _networkChanges = injected;
    } else if (!_usesSyntheticBackend) {
      final monitor = LocalNetworkMonitor();
      _networkMonitor = monitor;
      _ownsNetworkMonitor = true;
      _networkChanges = monitor.changes;
    } else {
      _networkMonitor = null;
      _networkChanges = null;
    }
    _localStores = HostLocalDataStores(
      receipt: widget.localAccountStore is AccountStateStore
          ? _stores.owner
          : null,
      gateway:
          widget.scheduleWidgetGateway ??
          (_usesSyntheticBackend ? null : platformScheduleWidgetGateway()),
      systemCalendarGateway:
          widget.systemCalendarGateway ??
          (_usesSyntheticBackend ? null : platformSystemCalendarGateway()),
      campusPreferenceStore: _stores.campus,
      placeStore: _stores.place,
      recentFeatureStore: _stores.recentFeature,
      bykcFilterStore: _stores.bykcFilter,
      reminderStore: _stores.reminder,
      systemCalendarStore: _stores.systemCalendar,
      cgyyDefaultsStore: _stores.cgyyDefaults,
      gradeScoreStore: widget.gradeScoreStore,
      webView: widget.media.webView,
    );
    _readySession?.phase.removeListener(_onPhase);
    if (_readySession case final prior?) unawaited(prior.dispose());
    _readySession = createSession != null
        ? createSession()
        : AppSession(
            telemetry: _recorder,
            diagnostics: _diagnostics,
            configDir: _usesSyntheticBackend
                ? 'synthetic'
                : defaultConfigDirectory(),
            bridge: adapter,
            localAccountStore: widget.localAccountStore,
            credentialVault: widget.credentialVault,
          );
    _sessionIssues = issueAccess(
      _diagnostics,
      widget.diagnosticReportExporter,
      session: _session,
    );
    _session.phase.addListener(_onPhase);
    _installCoordinators(appService: appService);
    if (!_wasBackgrounded) _listenNetworkChanges();
    _recorder.installed();
    if (appService != null) {
      _appSync!.startPeriodic();
    }
    unawaited(
      _appSync!.initialize(
        shouldPromptAtStartup: () async {
          try {
            final savedAccount = await widget.localAccountStore?.read();
            if (savedAccount?.canRestore == true &&
                savedAccount?.account != null) {
              return true;
            }
          } on Exception catch (error) {
            debugPrint(
              'startup savedAccount read failed: ${error.runtimeType}',
            );
          }
          try {
            final cred = await widget.credentialVault?.read();
            if (cred?.autoLogin == true) return true;
          } on Exception catch (error) {
            debugPrint(
              'startup credentialVault read failed: ${error.runtimeType}',
            );
          }
          return false;
        },
        onReady: ({required privacyAccepted}) async {
          if (_disposed) return;
          if (_wasBackgrounded) {
            _pendingStartupBootstrap = (privacyAccepted: privacyAccepted);
            return;
          }
          await _runStartupBootstrap(privacyAccepted: privacyAccepted);
        },
      ),
    );
  }

  void _recordFeatureOpened(String feature) => _recorder.opened(feature);

  void _connectTelemetry() {
    _recorder.connect(
      TelemetryClient(
        enabled: true,
        sink: (record) async {
          if (_disposed || _appSync?.privacyAccepted != true) return;
          final injected = widget.telemetry;
          if (injected != null) {
            final view = _popups?.view;
            if (_appSync!.appServiceAvailable &&
                (view?.consent != AppServiceConsent.agreed ||
                    view?.telemetryAllowed != true ||
                    view?.telemetryEnabled != true)) {
              return;
            }
            return injected.track(record.name, properties: record.properties);
          }
          await _appSync?.backend?.recordAppService(record);
        },
      ),
    );
  }

  Future<void> _runStartupBootstrap({required bool privacyAccepted}) async {
    if (_disposed) return;
    try {
      await _localStores.reconcilePreferences(widget.localAccountStore);
      await _login?.restoreSavedCredential();
      if (_disposed) return;
      await _session.bootstrap(triggerStartupRevalidation: privacyAccepted);
    } on Object catch (error, stackTrace) {
      if (_disposed) return;
      final session = _readySession;
      _readySession = null;
      if (session != null) unawaited(session.dispose());
      _updateStartup(
        () => _startupFailure = (
          error: recordStartupError(
            _diagnostics,
            DiagnosticInitializationStage.sessionState,
            error,
            stackTrace,
          ),
          stage: DiagnosticInitializationStage.sessionState,
        ),
      );
    }
  }

  void _installPopups(AppBootstrapBackend? appService) {
    _popups?.dispose();
    _popups = HostAppServicePopups(
      diagnostics: _diagnostics,
      telemetry: _recorder,
      preferences: _preferences,
      navigatorKey: _navigatorKey,
      messengerKey: _messengerKey,
      openExternalUrl: (url) => widget.openExternalUrl(url),
      lifecycle: (
        isDisposed: () => _disposed,
        isBackgrounded: () => _wasBackgrounded,
      ),
      onChanged: () => _updateStartup(() {}),
      appService: appService,
      loadVersion: () =>
          (widget.appInformation ?? SystemAppInformation()).version(),
    );
  }

  void _installCoordinators({AppBootstrapBackend? appService}) {
    _login?.dispose();
    _appSync?.dispose();
    _feedback?.dispose();
    _feedback = HostHomeFeedback(
      session: _session,
      messengerKey: _messengerKey,
      navigatorKey: _navigatorKey,
      isDisposed: () => _disposed,
      suppressErrorToast: () => _login?.isInPlaceOpen ?? false,
      onUpdateRequired: () => unawaited(
        _popups?.showUpdateRequiredPrompt() ?? Future<void>.value(),
      ),
    );
    _installPopups(appService);
    _appSync = HostAppServiceSync(
      onPrivacyAccepted: _connectTelemetry,
      retryOpen: _retryOpen,
      diagnostics: _diagnostics,
      preferences: _preferences,
      navigatorKey: _navigatorKey,
      isDisposed: () => _disposed,
      isBackgrounded: () => _wasBackgrounded,
      onChanged: () => _updateStartup(() {}),
      onRefreshBootstrap: ({required force}) =>
          _popups?.refresh(force: force) ?? Future<void>.value(),
      onViewUpdated: (view) => _popups?.applyView(view),
      appService: appService,
    );
    _login = HostLoginPresenter(
      session: _session,
      navigatorKey: _navigatorKey,
      clearPreferences: _localStores.clearSwitchedAccount,
      credentialVault: widget.credentialVault,
      isDisposed: () => _disposed,
      privacyAccepted: () => _appSync!.privacyAccepted,
      acceptPrivacy: () => _appSync!.acceptPrivacy(),
      openAppLink: (link) =>
          (widget.appInformation ?? SystemAppInformation()).open(link),
      appServiceAvailable: () => _appSync!.appServiceAvailable,
      issues: _sessionIssues,
      readDiagnostics: _diagnostics.exportText,
    );
  }

  void _onPhase() {
    if (_session.phase.value == AppPhase.login ||
        _session.phase.value == AppPhase.home) {
      _recorder.firstContent();
    }
    if (_session.phase.value == AppPhase.home) {
      final auth = _session.authenticated;
      if (auth != null) {
        final cloudSync = auth.cloudSync;
        cloudSync?.setRemotePreferenceCallbacks(
          onPreferences: _appearance.applySyncedPreferences,
        );
        _appearance.attachAccount(auth.account.id, cloudSync: cloudSync);
        if (cloudSync != null) {
          final themeStore = ThemePreferenceStore(values: _preferences);
          unawaited(
            _localStores
                .collectLegacyPreferencesForSync(
                  auth.accountKey,
                  themeStore: themeStore,
                )
                .then((legacy) async {
                  if (legacy.isNotEmpty && cloudSync.isOpened) {
                    await cloudSync.importLegacyAccountData(
                      legacyPreferences: legacy,
                    );
                  }
                })
                .catchError((Object _) {}),
          );
        }
      }
      return;
    }
    if (_session.phase.value != AppPhase.login) return;
    _appearance.attachAccount(null);
    _messengerKey.currentState?.removeCurrentMaterialBanner();
    _messengerKey.currentState?.removeCurrentSnackBar();
    _listenForLaunch();
  }

  @override
  void dispose() {
    unawaited(_appSync?.attempt(force: true));
    _disposed = true;
    _resumeGeneration++;
    _launch?.dispose();
    _popups?.dispose();
    _login?.dispose();
    _appSync?.dispose();
    _feedback?.dispose();
    _crashHandlers?.dispose();
    _stopNetworkChanges();
    _disposeOwnedNetworkMonitor();
    _networkMonitor = null;
    _backgrounded.dispose();
    _foregroundResumed.dispose();
    _appResumed.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _readySession?.phase.removeListener(_onPhase);
    unawaited(_readySession?.dispose());
    super.dispose();
  }

  Future<void> _resumeWithMonitor(
    LocalNetworkMonitor monitor,
    Duration backgroundDuration,
    int generation,
  ) async {
    final status = await monitor.resume();
    if (_disposed ||
        _wasBackgrounded ||
        generation != _resumeGeneration ||
        _readySession == null) {
      return;
    }
    _backgroundedAt = null;
    _completeForegroundResume(
      backgroundDuration: backgroundDuration,
      online: status.online,
      networkChanged: status.changed,
    );
  }

  void _completeForegroundResume({
    required Duration backgroundDuration,
    bool? online,
    bool networkChanged = false,
  }) {
    _listenNetworkChanges();
    unawaited(_popups?.refresh(force: false) ?? Future<void>.value());
    unawaited(_popups?.onAppResumed() ?? Future<void>.value());
    _popups?.sync();
    unawaited(_appSync?.attempt(force: false) ?? Future<void>.value());
    if (_pendingStartupBootstrap case final pending?) {
      _pendingStartupBootstrap = null;
      if (online != null) {
        _session.syncOfflineState(online: online);
      }
      unawaited(_runStartupBootstrap(privacyAccepted: pending.privacyAccepted));
    } else {
      unawaited(
        _session.onForegroundResumed(
          backgroundDuration: backgroundDuration,
          online: online,
          networkChanged: networkChanged,
        ),
      );
      _foregroundResumed.value++;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final enteringBackground = !_wasBackgrounded;
      _resumeGeneration++;
      if (enteringBackground) {
        _backgroundedAt ??= clock.now();
      }
      _stopNetworkChanges();
      _backgrounded.value = true;
      if (enteringBackground) {
        unawaited(_appSync?.attempt(force: true) ?? Future<void>.value());
      }
      return;
    }
    if (state != AppLifecycleState.resumed) {
      return;
    }
    if (_wasBackgrounded) {
      final backgroundedAt = _backgroundedAt;
      final rawDuration = backgroundedAt == null
          ? Duration.zero
          : clock.now().difference(backgroundedAt);
      final backgroundDuration = rawDuration.isNegative
          ? Duration.zero
          : rawDuration;
      _backgrounded.value = false;
      if (_readySession == null) {
        _backgroundedAt = null;
      } else if (_networkMonitor case final monitor?) {
        final generation = ++_resumeGeneration;
        unawaited(_resumeWithMonitor(monitor, backgroundDuration, generation));
      } else {
        _backgroundedAt = null;
        _completeForegroundResume(backgroundDuration: backgroundDuration);
      }
    }
    _appResumed.value++;
  }

  @override
  Widget build(BuildContext context) => _buildApplication();
}
