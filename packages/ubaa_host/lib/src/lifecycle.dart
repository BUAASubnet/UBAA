part of 'ubaa_app_host.dart';

class _UbaaAppHostState extends State<UbaaAppHost> with WidgetsBindingObserver {
  AppController? _readyController;
  AppController get _controller => _readyController!;
  late CourseHubController _courseHub;
  late HostStores _stores;
  late GradeScoreStore _gradeScoreStore;
  late GradeScoreWatch _gradeWatch;
  late final _preferences =
      widget.preferenceValues ??
      (widget.backend != null || widget.backendFactory != null
          ? MemoryPreferenceValues()
          : PluginPreferenceValues());
  late final _diagnostics =
      widget.startupDiagnostics ?? newStartupDiagnostics(_preferences);
  ({UiError error, DiagnosticInitializationStage stage})? _startupFailure;
  int _startupGeneration = 0;
  void _updateStartup(VoidCallback update) {
    if (mounted) setState(update);
  }

  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final _navigatorKey = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  bool get _usesSyntheticBackend =>
      widget.backend != null || widget.backendFactory != null;
  int _preferenceRevision = 0;
  void _preferencesChanged() => setState(() => _preferenceRevision++);
  late final HostLocalData _localData = HostLocalData(
    controller: () => _controller,
    stores: HostLocalDataStores(
      campusPreferenceStore: _stores.campus,
      placeStore: _stores.place,
      recentFeatureStore: _stores.recentFeature,
      bykcFilterStore: _stores.bykcFilter,
      reminderStore: _stores.reminder,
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
    if (_disposed || _readyController == null) return;
    final next = AccountScopeControls(
      scope: _controller.accountScope,
      onCampusPreferenceChanged: _localData.campusPreferenceChanged,
    );
    if (_accountScopeControls.value != next) {
      _accountScopeControls.value = next;
    }
  }

  void _syncHomeFrameCallback() {
    if (_disposed || _readyController == null) return;
    if (_controller.phase != AppPhase.home) {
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
      if (!_disposed && _controller.phase == AppPhase.home) {
        _homeFrameReported = true;
        _widgets?.onHomeFrame();
        _controller.onHomeFirstFrame();
        _retryPendingRecovery();
      }
    });
  }

  void _syncLocalPreferences() {
    if (_controller.phase != AppPhase.home) {
      if (_inHomePhase) {
        _inHomePhase = false;
        _homeSessionEpoch++;
      }
      _homeFrameReported = false;
      _homeFrameCallbackScheduled = false;
      _places.clear();
      _localData.unbindCampusPreference();
      _syncAccountScopeControls();
      return;
    }
    _inHomePhase = true;
    _syncHomeFrameCallback();
    final owner = _controller.localDataOwnerScope;
    final previousMigration = _localData.preferenceMigration;
    _localData.migratePreferences(owner);
    _localData.syncCampusPreference(
      owner,
      migrating: previousMigration != _localData.preferenceMigration,
    );
    _syncAccountScopeControls();
    _places.bind(owner);
  }

  bool _wasBackgrounded = false;
  // 启动和登录期间收到的恢复事件，等首页首帧后再交给同一恢复任务。
  bool _inHomePhase = false;
  bool _homeFrameReported = false;
  bool _homeFrameCallbackScheduled = false;
  bool _resumeRecoveryPending = false;
  bool _recoveryInFlight = false;
  bool _disposed = false;
  int _homeSessionEpoch = 0;
  HostHomeFeedback? _feedback;
  HostAppServiceSync? _appSync;
  HostLoginPresenter? _login;
  HostAppServicePopups? _popups;
  late HostFeatureAccess _features;
  final _accountScopeControls = ValueNotifier<AccountScopeControls>(
    const AccountScopeControls(scope: AccountScope.initial),
  );
  late final HostCallbackCache _callbackCache = HostCallbackCache();
  late final Future<bool> Function(AppLink) _openAppLinkCallback = (link) =>
      (widget.appInformation ?? SystemAppInformation()).open(link);
  late final Future<String?> Function(String) _exportReportCallback =
      (summary) async {
        final controller = _readyController;
        final report = controller == null
            ? summary
            : await controller.exportFullDiagnostics(summary: summary);
        return widget.diagnosticReportExporter.export(report);
      };
  DartCrashHandlers? _crashHandlers;
  bool get _mobile =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.operatingSystem == 'ohos';

  final _shellKey = GlobalKey<WidgetNavigationState>();
  ScheduleWidgetCoordinator? _widgets;
  void _checkHomeGrades() {
    if (_disposed ||
        !_controller.homeVisible ||
        _controller.phase != AppPhase.home ||
        (_controller.usesLocalRecovery &&
            _controller.sessionRecoveryStatus != SessionRecoveryStatus.ready))
      return;
    final home = _controller.homeState;
    if (!home.projected ||
        home.busy ||
        home.sources.values.any((s) => s.status == FeatureLoadStatus.idle))
      return;
    unawaited(_gradeWatch.check());
  }

  Stream<bool>? _networkChanges;
  StreamSubscription<bool>? _networkSubscription;

  void _listenNetworkChanges() {
    if (_wasBackgrounded) return;
    _networkSubscription ??= _networkChanges?.listen(
      (online) => _controller.onNetworkChanged(online: online),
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
      _installBackend(backend);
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

  void _installBackend(UbaaBackend opened) {
    final backend = widget.backend;
    _installPreferenceStores();
    final backendFactory = widget.backendFactory ?? _createBackend;
    _readyController = AppController(
      diagnostics: _diagnostics,
      backend: opened,
      privacyAccepted: false,
      backendFactory: backend == null ? backendFactory : null,
      credentialVault: widget.credentialVault,
      localAccountStore: widget.localAccountStore,
      telemetry: widget.telemetry,
      onReadSchedulerTrace: widget.onReadSchedulerTrace,
    );
    _courseHub = CourseHubController(_controller);
    _controller.setAppForeground(!_wasBackgrounded);
    _controller.attachHomePresentation(
      visible: widget.initialDestination == UiDestination.home,
    );
    _gradeScoreStore =
        widget.gradeScoreStore ??
        (backend != null
            ? MemoryGradeScoreStore()
            : ControllerGradeScoreStore(_controller));
    _gradeWatch = GradeScoreWatch(
      controller: _controller,
      store: _gradeScoreStore,
      onCheckComplete: widget.onGradeCheckComplete,
    );
    _controller.addListener(_syncLocalPreferences);
    _controller.addListener(_checkHomeGrades);
    _controller.addListener(_retryPendingRecovery);
    _installCoordinators();
    _networkChanges =
        widget.networkChanges ??
        (widget.backend == null && widget.backendFactory == null
            ? LocalNetworkMonitor().changes
            : null);
    _listenNetworkChanges();
    if (widget.backend == null && widget.backendFactory == null) {
      _crashHandlers = DartCrashHandlers.install(_controller.recordAppCrash);
    }
    if (opened is AppServiceBackend) {
      _appSync!.startPeriodic();
    }
    unawaited(_appSync!.initialize());
  }

  void _installCoordinators() {
    _feedback = HostHomeFeedback(
      controller: _controller,
      messengerKey: _messengerKey,
      navigatorKey: _navigatorKey,
      isDisposed: () => _disposed,
    );
    _appSync = HostAppServiceSync(
      controller: _controller,
      preferences: _preferences,
      navigatorKey: _navigatorKey,
      materialRecovery: widget.materialRecovery,
      isDisposed: () => _disposed,
      isBackgrounded: () => _wasBackgrounded,
      onChanged: () => _updateStartup(() {}),
    );
    _login = HostLoginPresenter(
      controller: _controller,
      navigatorKey: _navigatorKey,
      isDisposed: () => _disposed,
      isBackgrounded: () => _wasBackgrounded,
      privacyAccepted: () => _appSync!.privacyAccepted,
      acceptPrivacy: () => _appSync!.acceptPrivacy(),
      openAppLink: (link) =>
          (widget.appInformation ?? SystemAppInformation()).open(link),
    );
    _popups = HostAppServicePopups(
      controller: _controller,
      preferences: _preferences,
      navigatorKey: _navigatorKey,
      messengerKey: _messengerKey,
      openExternalUrl: (url) => widget.openExternalUrl(url),
      isDisposed: () => _disposed,
      isBackgrounded: () => _wasBackgrounded,
    );
    _syncAccountScopeControls();
    _callbackCache.reset();
    _features = HostFeatureAccess(
      controller: _controller,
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
      homeSessionEpoch: () => _homeSessionEpoch,
      gradeWatch: () => _gradeWatch,
    );
    _widgets = ScheduleWidgetCoordinator(
      controller: _controller,
      gateway:
          widget.scheduleWidgetGateway ??
          (_usesSyntheticBackend ? null : platformScheduleWidgetGateway()),
      launch: widget.widgetLaunchChannel ?? platformWidgetLaunchChannel(),
      shellKey: _shellKey,
      messengerKey: _messengerKey,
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
    WidgetsBinding.instance.removeObserver(this);
    _accountScopeControls.dispose();
    if (_readyController == null) {
      super.dispose();
      return;
    }
    _controller.removeListener(_syncLocalPreferences);
    _controller.removeListener(_checkHomeGrades);
    _controller.removeListener(_retryPendingRecovery);
    _gradeWatch.dispose();
    _courseHub.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_wasBackgrounded &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused) &&
        _readyController?.phase == AppPhase.home) {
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
      _readyController?.setAppForeground(false);
      return;
    }
    // inactive 已有可见窗口；桌面可能一直没有焦点，不能等待 resumed 才解暂停。
    final visible =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    if (visible && _wasBackgrounded) {
      _wasBackgrounded = false;
      if (_readyController == null) return;
      _listenNetworkChanges();
      _controller.setAppForeground(true);
      _popups?.sync();
      unawaited(_appSync?.attempt(force: false) ?? Future<void>.value());
      unawaited(_controller.refreshAppBootstrap());
      if (_recoveryInFlight) return;
      _resumeRecoveryPending = true;
      _retryPendingRecovery();
    }
  }

  void _retryPendingRecovery() {
    if (_disposed ||
        _wasBackgrounded ||
        !_homeFrameReported ||
        !_resumeRecoveryPending ||
        _recoveryInFlight)
      return;
    if (_controller.isRebuildingBackend ||
        _controller.isLoggingIn ||
        _controller.phase == AppPhase.checkingSession) {
      return;
    }
    if (_controller.phase == AppPhase.home && _controller.error != null) return;
    _resumeRecoveryPending = false;
    _recoveryInFlight = true;
    unawaited(_recoverBackend());
  }

  Future<void> _recoverBackend() async {
    try {
      await _controller.resumeSession();
    } finally {
      _recoveryInFlight = false;
      if (!_disposed) _retryPendingRecovery();
    }
  }

  @override
  Widget build(BuildContext context) => _buildApplication();
}
