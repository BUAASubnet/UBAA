part of 'ubaa_app_host.dart';

class _UbaaAppHostState extends State<UbaaAppHost> with WidgetsBindingObserver {
  AppSession? _readySession;
  AppSession get _session => _readySession!;
  late HostSessionBindings _bindings;
  late HostStores _stores;
  late GradeScoreStore _gradeScoreStore;
  HostGradeScoreWatch? _gradeWatch;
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
  int _preferenceRevision = 0;
  void _preferencesChanged() => setState(() => _preferenceRevision++);
  late final HostLocalData _localData = HostLocalData(
    session: () => _session,
    stores: HostLocalDataStores(
      campusPreferenceStore: _stores.campus,
      placeStore: _stores.place,
      recentFeatureStore: _stores.recentFeature,
      bykcFilterStore: _stores.bykcFilter,
      reminderStore: _stores.reminder,
      study: _stores.study,
      cgyyDefaultsStore: _stores.cgyyDefaults,
      gradeScoreStore: _gradeScoreStore,
    ),
    isMounted: () => mounted,
    restorePlaces: _places.restore,
    preferencesChanged: _preferencesChanged,
    revokeScheduleWidgets: () => _widgets?.revoke() ?? Future<void>.value(),
  );
  late final _places = HostPlacePreferences(
    store: () => _stores.place,
    migration: () => _localData.preferenceMigration,
    isDisposed: () => _disposed,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );
  late final _appearance = HostAppearance(
    initialThemeMode: widget.initialThemeMode,
    initialAccent: widget.initialAccent,
    nativeTheme: widget.nativeThemeSync ?? NativeThemeSync(),
    isDisposed: () => _disposed,
    onChanged: () {
      if (mounted) setState(() {});
    },
  );

  void _syncAccountScopeControls() {
    if (_disposed || _readySession == null) return;
    final next = AccountScopeControls(
      scope: _session.accountScope.value,
      onCampusPreferenceChanged: _localData.campusPreferenceChanged,
    );
    if (_accountScopeControls.value != next) {
      _accountScopeControls.value = next;
    }
  }

  void _syncHomeFrameCallback() {
    if (_disposed || _readySession == null) return;
    if (_session.phase.value != AppPhase.home) {
      _homeFrameReported = false;
      _homeFrameCallbackScheduled = false;
      return;
    }
    final needsWidgetLink = _widgets?.needsHomeFrame ?? false;
    if ((_homeFrameReported && !needsWidgetLink) ||
        _homeFrameCallbackScheduled) {
      return;
    }
    _homeFrameCallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeFrameCallbackScheduled = false;
      if (!_disposed && _session.phase.value == AppPhase.home) {
        _homeFrameReported = true;
        _widgets?.onHomeFrame();
        _checkHomeGrades();
      }
    });
  }

  bool _canCheckGrades() =>
      !_disposed &&
      !_wasBackgrounded &&
      _homeFrameReported &&
      _session.phase.value == AppPhase.home;

  void _checkHomeGrades() {
    if (_canCheckGrades()) _gradeWatch?.onHomeReady(_bindings.homeState.value);
  }

  void _syncLocalPreferences() {
    if (_readySession != null && _session.phase.value != AppPhase.home) {
      _messengerKey.currentState?.removeCurrentMaterialBanner();
      _messengerKey.currentState?.removeCurrentSnackBar();
    }
    _gradeWatch?.syncScope();
    if (_session.phase.value != AppPhase.home) {
      if (_inHomePhase || _session.phase.value == AppPhase.login) {
        _stores.study?.signOut().ignore();
      }
      if (_inHomePhase) {
        _inHomePhase = false;
        _places.clear();
        _localData.unbindCampusPreference();
        _syncAccountScopeControls();
      }
      return;
    }
    if (!_inHomePhase && _session.assistant == null) {
      _stores.study?.signOut().ignore();
    }
    _inHomePhase = true;
    final owner = _features.currentOwnerScope();
    _places.bind(owner);
    final user = _session.user.value;
    final migrating = _localData.migratePreferences(
      owner,
      aliases: [
        if (user?.schoolId case final id? when id.isNotEmpty) id,
        if (user != null && user.username.isNotEmpty) user.username,
      ],
    );
    _localData.syncCampusPreference(owner, migrating: migrating);
    _syncAccountScopeControls();
  }

  final _shellKey = GlobalKey<WidgetNavigationState>();
  final _accountScopeControls = ValueNotifier<AccountScopeControls>(
    const AccountScopeControls(scope: AccountScope.initial),
  );
  final _callbackCache = HostCallbackCache();
  late final HostFeatureAccess _features;
  HostHomeFeedback? _feedback;
  HostAppServiceSync? _appSync;
  HostLoginPresenter? _login;
  HostAppServicePopups? _popups;
  ScheduleWidgetCoordinator? _widgets;
  bool _homeFrameReported = false;
  bool _homeFrameCallbackScheduled = false;
  bool _inHomePhase = false;
  bool _disposed = false;
  bool _wasBackgrounded = false;
  UiError? _materialRecoveryNotice;
  ({bool privacyAccepted})? _pendingStartupBootstrap;
  DartCrashHandlers? _crashHandlers;
  late TelemetryClient _appServiceTelemetry;
  LocalNetworkMonitor? _networkMonitor;
  Stream<bool>? _networkChanges;
  StreamSubscription<bool>? _networkSubscription;
  bool get _mobile =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.operatingSystem == 'ohos';

  void _listenNetworkChanges() {
    _networkSubscription ??= _networkChanges?.listen(
      (online) => _readySession?.onNetworkChanged(online),
      onError: (Object _) {},
    );
  }

  void _stopNetworkChanges() {
    final subscription = _networkSubscription;
    _networkSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
  }

  @override
  void initState() {
    super.initState();
    _wasBackgrounded = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.paused ||
      AppLifecycleState.hidden ||
      AppLifecycleState.detached => true,
      _ => false,
    };
    WidgetsBinding.instance.addObserver(this);
    if (widget.materialRecovery case final recovery?) {
      _materialRecoveryNotice = _diagnostics.recordMaterialRecovery(
        recovery,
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
    final preferences = _preferences;
    _stores = HostStores.resolve(
      preferences: preferences,
      usePreferenceValues: widget.preferenceValues != null,
      synthetic: _usesSyntheticBackend,
      reminder: widget.reminderStore,
      bykcFilter: widget.bykcFilterStore,
      cgyyDefaults: widget.cgyyDefaultsStore,
      recentFeature: widget.recentFeatureStore,
    );
    _appearance.attach(
      ThemePreferenceStore(values: preferences),
      startupResolved: isStartupAppearanceResolved(_diagnostics),
    );
  }

  void _installBridge(
    BridgeAdapter adapter, {
    AppSession Function()? createSession,
    AppBootstrapBackend? appService,
  }) {
    _installPreferenceStores();
    if (widget.networkChanges case final injected?) {
      _networkChanges = injected;
    } else if (!_usesSyntheticBackend) {
      _networkMonitor?.dispose();
      final monitor = LocalNetworkMonitor();
      _networkMonitor = monitor;
      _networkChanges = monitor.changes;
    } else {
      _networkChanges = null;
    }
    _gradeScoreStore = widget.gradeScoreStore ?? MemoryGradeScoreStore();
    _readySession = createSession != null
        ? createSession()
        : AppSession(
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
    _bindings = HostSessionBindings(session: _session);
    _gradeWatch = HostGradeScoreWatch(
      session: _session,
      store: _gradeScoreStore,
      onCheckComplete: widget.onGradeCheckComplete,
      autoCheckAllowed: _canCheckGrades,
      onChanged: () {
        if (mounted && _readySession != null) setState(() {});
      },
    );
    _bindings.homeState.addListener(_checkHomeGrades);
    _session.phase.addListener(_syncLocalPreferences);
    _session.user.addListener(_syncLocalPreferences);
    _session.accountScope.addListener(_syncAccountScopeControls);
    _installCoordinators(appService: appService);
    if (!_wasBackgrounded) _listenNetworkChanges();
    _appServiceTelemetry = TelemetryClient(
      enabled: appService != null,
      sink: appService?.recordAppService,
    );
    _crashHandlers ??= DartCrashHandlers.install(_recordCrash);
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
          } on Object {}
          try {
            final cred = await widget.credentialVault?.read();
            if (cred?.autoLogin == true) return true;
          } on Object {}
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

  Future<void> _recordCrash(Object error, StackTrace? trace) {
    if (!_disposed) {
      _diagnostics.capture(
        DiagnosticOperation.crash,
        error,
        trace ?? StackTrace.current,
      );
    }
    return _trackTelemetry(TelemetryEvents.crash, {
      'feature': 'app',
      'route': 'none',
      'error_code': dartCrashCode(error),
      'error_kind': 'internal',
      'retryable': false,
      if (telemetrySource(trace) case final source?) 'source': source,
    });
  }

  void _recordFeatureOpened(String feature) {
    unawaited(
      _trackTelemetry(TelemetryEvents.featureOpened, {'feature': feature}),
    );
  }

  Future<void> _trackTelemetry(
    String event,
    Map<String, Object?> fields,
  ) async {
    if (_disposed || _appSync?.privacyAccepted != true) return;
    if (widget.telemetry case final injected?) {
      final view = _popups?.view;
      if (_appSync?.appServiceAvailable == true &&
          (view?.consent != AppServiceConsent.agreed ||
              view?.telemetryAllowed != true ||
              view?.telemetryEnabled != true)) {
        return;
      }
      await injected.track(event, properties: fields);
      return;
    }
    await _appServiceTelemetry.track(event, properties: fields);
  }

  Future<void> _runStartupBootstrap({required bool privacyAccepted}) async {
    if (_disposed) return;
    try {
      await _login?.restoreSavedCredential();
      if (_disposed) return;
      await _session.bootstrap(triggerStartupRevalidation: privacyAccepted);
      if (_materialRecoveryNotice case final notice?) {
        _materialRecoveryNotice = null;
        showMaterialRecoveryNotice(_messengerKey, _session, notice);
      }
    } on Object catch (error, stackTrace) {
      if (_disposed) return;
      _bindings.dispose();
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

  void _installCoordinators({AppBootstrapBackend? appService}) {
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
    _popups = HostAppServicePopups(
      diagnostics: _diagnostics,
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
    );
    _appSync = HostAppServiceSync(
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
      credentialPersistenceAvailable: widget.credentialVault != null,
      credentialVault: widget.credentialVault,
      isDisposed: () => _disposed,
      privacyAccepted: () => _appSync!.privacyAccepted,
      acceptPrivacy: () => _appSync!.acceptPrivacy(),
      openAppLink: (link) =>
          (widget.appInformation ?? SystemAppInformation()).open(link),
      appServiceAvailable: () => _appSync!.appServiceAvailable,
      readDiagnostics: _diagnostics.exportText,
    );
    _syncAccountScopeControls();
    _callbackCache.reset();
    _features = HostFeatureAccess(
      onTaskLogin: (context, task) =>
          _login!.showInPlaceLogin(context, task: task),
      session: _session,
      bindings: _bindings,
      cache: _callbackCache,
      inputs: () => HostFeatureInputs(
        media: widget.media,
        agendaFileSaver: widget.agendaFileSaver,
        bhpanFilePicker: widget.bhpanFilePicker,
        bhpanFileSaver: widget.bhpanFileSaver,
        bhpanFilePreviewer: widget.bhpanFilePreviewer,
        appInformation: widget.appInformation,
        urlOpener: widget.urlOpener,
        openExternalUrl: widget.openExternalUrl,
      ),
      localData: () => _localData,
      stores: () => _stores,
      savePlace: _places.save,
      gradeWatch: () => _gradeWatch,
    );
    _widgets = ScheduleWidgetCoordinator(
      session: _session,
      gateway:
          widget.scheduleWidgetGateway ??
          (_usesSyntheticBackend ? null : platformScheduleWidgetGateway()),
      launch: widget.widgetLaunchChannel ?? platformWidgetLaunchChannel(),
      shellKey: _shellKey,
      agendaRevision: _bindings.agendaRevision,
      reminder: _features.widgetReminder,
      isDisposed: () => _disposed,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _widgets?.dispose();
    _popups?.dispose();
    _login?.dispose();
    _appSync?.dispose();
    _feedback?.dispose();
    _crashHandlers?.dispose();
    _stopNetworkChanges();
    _networkMonitor?.dispose();
    _networkMonitor = null;
    WidgetsBinding.instance.removeObserver(this);
    _accountScopeControls.dispose();
    if (_readySession == null) {
      super.dispose();
      return;
    }
    _bindings.homeState.removeListener(_checkHomeGrades);
    _gradeWatch?.dispose();
    _features.dispose();
    _session.phase.removeListener(_syncLocalPreferences);
    _session.user.removeListener(_syncLocalPreferences);
    _session.accountScope.removeListener(_syncAccountScopeControls);
    _bindings.dispose();
    unawaited(_session.dispose());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_wasBackgrounded &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        _readySession?.phase.value == AppPhase.home) {
      _widgets?.publish(immediate: true);
    }
    if (state == AppLifecycleState.resumed) _widgets?.onResumed();
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final enteringBackground = !_wasBackgrounded;
      _wasBackgrounded = true;
      if (enteringBackground && _mobile) {
        unawaited(_appSync?.attempt(force: true) ?? Future<void>.value());
      }
      _stopNetworkChanges();
      return;
    }
    final visible =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (visible && _wasBackgrounded) {
      _wasBackgrounded = false;
      if (_readySession == null) return;
      _listenNetworkChanges();
      unawaited(_popups?.refresh(force: false) ?? Future<void>.value());
      _popups?.sync();
      _syncLocalPreferences();
      unawaited(_appSync?.attempt(force: false) ?? Future<void>.value());
      if (_pendingStartupBootstrap case final pending?) {
        _pendingStartupBootstrap = null;
        unawaited(
          _runStartupBootstrap(privacyAccepted: pending.privacyAccepted),
        );
      } else {
        _bindings.onForegroundResumed();
        unawaited(_session.onForegroundResumed());
        _gradeWatch?.onForegroundResumed();
      }
    }
  }

  @override
  Widget build(BuildContext context) => _buildApplication();
}
