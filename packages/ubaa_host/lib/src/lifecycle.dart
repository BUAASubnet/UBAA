part of 'ubaa_app_host.dart';

class _UbaaAppHostState extends State<UbaaAppHost> with WidgetsBindingObserver {
  AppController? _readyController;
  AppController get _controller => _readyController!;
  late CourseHubController _courseHub;
  late YgdkReminderStore _reminderStore;
  late GradeScoreStore _gradeScoreStore;
  late BykcCourseFilterStore _bykcFilterStore;
  late CgyyReservationDefaultsStore _cgyyDefaultsStore;
  late RecentFeatureStore _recentFeatureStore;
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
  bool _privacyAccepted = false;
  void _updateStartup(VoidCallback update) {
    if (mounted) setState(update);
  }

  final _messengerKey = GlobalKey<ScaffoldMessengerState>();
  late final _navigatorKey = widget.navigatorKey ?? GlobalKey<NavigatorState>();
  DialogRoute<void>? _captchaDialogRoute;
  StreamSubscription<void>? _updatePromptSubscription;
  bool _updatePromptOpen = false;
  bool _appServicePopupOpen = false;
  bool _updateReminderLoaded = false;
  String? _snoozedUpdateVersion;
  DateTime? _updateReminderAt;
  Timer? _updateReminderTimer;
  ModalRoute<dynamic>? _loginSheetRoute;
  bool _captchaDialogScheduled = false;
  UiError? _scheduledHomeFeedback;
  late PlacePreferenceStore _placeStore;
  late final CampusPreferenceStore _campusPreferenceStore =
      widget.preferenceValues == null && _usesSyntheticBackend
      ? MemoryCampusPreferenceStore()
      : PreferencesCampusPreferenceStore(
          scope: _usesSyntheticBackend ? 'synthetic' : defaultConfigDirectory(),
          values: _preferences,
        );
  bool get _usesSyntheticBackend =>
      widget.backend != null || widget.backendFactory != null;
  late ThemePreferenceStore _themeStore;
  String? _placeOwner;
  Map<String, String> _placePreferences = {};
  final _pendingPlaceEdits = <String, ({String value, int revision})>{};
  int _placeEditRevision = 0;
  int _preferenceRevision = 0;
  void _preferencesChanged() => setState(() => _preferenceRevision++);
  late final HostLocalData _localData = HostLocalData(
    controller: () => _controller,
    stores: HostLocalDataStores(
      campusPreferenceStore: _campusPreferenceStore,
      placeStore: _placeStore,
      recentFeatureStore: _recentFeatureStore,
      bykcFilterStore: _bykcFilterStore,
      reminderStore: _reminderStore,
      cgyyDefaultsStore: _cgyyDefaultsStore,
      gradeScoreStore: _gradeScoreStore,
    ),
    isMounted: () => mounted,
    restorePlaces: _restorePlaces,
    preferencesChanged: _preferencesChanged,
    revokeScheduleWidgets: _revokeScheduleWidgets,
  );
  int _themeRevision = 0;
  ThemeMode _themeMode = ThemeMode.system;
  int _accentRevision = 0;
  UbaaAccent _accent = UbaaAccent.blue;

  late final _nativeTheme = widget.nativeThemeSync ?? NativeThemeSync();

  void _setThemeMode(ThemeMode value) {
    _themeRevision++;
    setState(() => _themeMode = value);
    unawaited(_themeStore.write(value.name).catchError((Object _) {}));
    unawaited(_nativeTheme.apply(value.name));
  }

  void _setAccent(UbaaAccent value) {
    if (value == _accent) return;
    _accentRevision++;
    setState(() => _accent = value);
    unawaited(_themeStore.writeAccent(value.name).catchError((Object _) {}));
  }

  Future<void> _restoreAccent() async {
    final revision = _accentRevision;
    final value = UbaaAccent.parse(await _themeStore.readAccent());
    // 本次打开后用户已选择的主题色优先于迟到的读取结果。
    if (mounted && revision == _accentRevision && value != _accent) {
      setState(() => _accent = value);
    }
  }

  Future<void> _restoreTheme() async {
    final revision = _themeRevision;
    final mode = await _themeStore.read();
    if (mounted && revision == _themeRevision) {
      final value = ThemeMode.values.byName(mode);
      if (value != _themeMode) setState(() => _themeMode = value);
      unawaited(_nativeTheme.apply(mode));
    }
  }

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
    final needsWidgetLink =
        _pendingWidgetLink != null ||
        (_widgetLaunch != null &&
            _widgetHomeOwner != null &&
            _widgetColdOwner != _widgetHomeOwner);
    if ((_homeFrameReported && !needsWidgetLink) ||
        _homeFrameCallbackScheduled) {
      return;
    }
    _homeFrameCallbackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _homeFrameCallbackScheduled = false;
      if (!_disposed && _controller.phase == AppPhase.home) {
        _homeFrameReported = true;
        if (_pendingWidgetLink case final raw?) {
          _pendingWidgetLink = null;
          unawaited(_launchWidgetLink(raw));
        }
        unawaited(_takeWidgetLink(cold: true));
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
      _placeOwner = null;
      _placePreferences = {};
      _pendingPlaceEdits.clear();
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
    if (_placeOwner == owner.accountKey) return;
    _placeOwner = owner.accountKey;
    _placePreferences = {};
    _pendingPlaceEdits.clear();
    if (owner.accountKey.isEmpty) return;
    unawaited(_restorePlaces(owner));
  }

  Future<void> _restorePlaces(LocalDataOwnerScope owner) async {
    final value = await _placeStore.read(owner.accountKey);
    try {
      owner.checkCurrent();
      if (mounted)
        setState(() {
          // 本次打开后用户已选择的地点优先于迟到的普通偏好。
          _placePreferences = {...value, ..._placePreferences};
        });
    } on Object {
      /* 旧账号的异步读取结果丢弃。 */
    }
  }

  Future<void> _savePlace(
    LocalDataOwnerScope owner,
    String key,
    String value,
  ) async {
    try {
      owner.checkCurrent();
      if (!UiPlaceKeys.all.contains(key)) return;
      _placePreferences = {..._placePreferences, key: value};
      _pendingPlaceEdits[key] = (value: value, revision: ++_placeEditRevision);
      // 迁移和保存共用存储队列，保存只提交显式选择。
      await _localData.preferenceMigration;
      owner.checkCurrent();
      final edits = Map.of(_pendingPlaceEdits);
      if (edits.isEmpty) return;
      await _placeStore.mergePlaces(
        owner.accountKey,
        edits.map((key, edit) => MapEntry(key, edit.value)),
      );
      owner.checkCurrent();
      // 保存进行期间，用户可能又修改了同一地点。
      _pendingPlaceEdits.removeWhere((key, edit) => edits[key] == edit);
    } on Object {
      /* 普通偏好写失败不打断操作。 */
    }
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
  UiError? _lastPresentedLoginError;
  final _accountScopeControls = ValueNotifier<AccountScopeControls>(
    const AccountScopeControls(scope: AccountScope.initial),
  );
  late final HostCallbackCache _callbackCache = HostCallbackCache();
  late final Future<bool> Function() _openFeedbackCallback = () =>
      (widget.appInformation ?? SystemAppInformation()).open(AppLink.feedback);
  late final Future<String?> Function(String) _exportReportCallback =
      (summary) {
        final controller = _readyController;
        final report = controller == null
            ? summary
            : controller.exportFullDiagnostics(summary: summary);
        return widget.diagnosticReportExporter.export(report);
      };
  // 宿主只定期检查，Core 按持久化的实际尝试时间限制六小时间隔。
  static const _appServiceInterval = Duration(minutes: 30);
  Timer? _appServiceTimer;
  bool _appServiceBusy = false;
  DartCrashHandlers? _crashHandlers;
  bool get _mobile =>
      Platform.isAndroid ||
      Platform.isIOS ||
      Platform.operatingSystem == 'ohos';

  Future<void> _attemptAppService({
    required bool force,
    bool startup = false,
  }) async {
    if (_disposed || _appServiceBusy || _readyController == null) return;
    _appServiceBusy = true;
    try {
      await _controller.refreshAppService();
      if (_disposed || !_controller.appService.available) return;
      if (startup) await _controller.recordAppStarted();
      if (_disposed) return;
      await _controller.uploadAppService(force: force);
    } on Object {
      // 统计服务失败不影响启动、前台恢复或业务输出。
    } finally {
      _appServiceBusy = false;
    }
  }

  ScheduleWidgetPublisher? _scheduleWidgetPublisher;
  final _shellKey = GlobalKey<WidgetNavigationState>();
  WidgetLaunchChannel? _widgetLaunch;
  String? _widgetColdOwner;
  String? _pendingWidgetLink;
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

  (String?, Object)? _scheduleWidgetStamp;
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
    _themeMode = widget.initialThemeMode;
    _accent = widget.initialAccent;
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
    _placeStore = widget.preferenceValues == null && _usesSyntheticBackend
        ? PlacePreferenceStore.memory(allowedKeys: UiPlaceKeys.all)
        : PlacePreferenceStore(
            scope: _usesSyntheticBackend
                ? 'synthetic'
                : defaultConfigDirectory(),
            allowedKeys: UiPlaceKeys.all,
            values: preferences,
          );
    _themeStore = ThemePreferenceStore(values: preferences);
    if (_resolvedStartupAppearances[_diagnostics] == null) {
      unawaited(_restoreTheme());
      unawaited(_restoreAccent());
    } else {
      unawaited(_nativeTheme.apply(_themeMode.name));
    }
    _reminderStore =
        widget.reminderStore ??
        (_usesSyntheticBackend
            ? MemoryYgdkReminderStore()
            : PreferencesYgdkReminderStore(scope: defaultConfigDirectory()));
    _bykcFilterStore =
        widget.bykcFilterStore ??
        (_usesSyntheticBackend
            ? MemoryBykcCourseFilterStore()
            : PreferencesBykcCourseFilterStore(
                scope: defaultConfigDirectory(),
              ));
    _cgyyDefaultsStore =
        widget.cgyyDefaultsStore ??
        (_usesSyntheticBackend
            ? MemoryCgyyReservationDefaultsStore()
            : PreferencesCgyyReservationDefaultsStore(
                scope: defaultConfigDirectory(),
              ));
    _recentFeatureStore =
        widget.recentFeatureStore ??
        (_usesSyntheticBackend
            ? MemoryRecentFeatureStore()
            : PreferencesRecentFeatureStore(scope: defaultConfigDirectory()));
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
    _controller.addListener(_showHomeFeedback);
    _controller.addListener(_syncCaptchaDialog);
    _controller.addListener(_syncAppServicePopup);
    _syncAccountScopeControls();
    _callbackCache.reset();
    unawaited(_loadUpdateReminder());
    _updatePromptSubscription = _controller.updatePromptRequests.listen(
      (_) => unawaited(_showUpdatePrompt()),
    );
    final widgetGateway =
        widget.scheduleWidgetGateway ??
        (widget.backend == null && widget.backendFactory == null
            ? (Platform.isIOS
                  ? const IOSScheduleWidgetGateway()
                  : Platform.isAndroid
                  ? const AndroidScheduleWidgetGateway()
                  : Platform.operatingSystem == 'ohos'
                  ? const OhosScheduleWidgetGateway()
                  : null)
            : null);
    if (widgetGateway != null) {
      _scheduleWidgetPublisher = ScheduleWidgetPublisher(widgetGateway);
      _controller.addListener(_syncScheduleWidgets);
    }
    _widgetLaunch =
        widget.widgetLaunchChannel ??
        (Platform.isIOS ||
                Platform.isAndroid ||
                Platform.operatingSystem == 'ohos'
            ? WidgetLaunchChannel()
            : null);
    _widgetLaunch?.listen(_launchWidgetLink);
    if (_widgetLaunch != null) _controller.addListener(_syncWidgetLaunchOwner);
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
      // 首次读取可能暂时失败，定时检查仍需恢复待上传和待删除任务。
      _appServiceTimer ??= Timer.periodic(_appServiceInterval, (_) {
        if (_wasBackgrounded) return;
        unawaited(_attemptAppService(force: false));
        unawaited(_controller.refreshAppBootstrap());
      });
    }
    unawaited(_initializeWithPrivacy());
  }

  @override
  void dispose() {
    _disposed = true;
    _widgetLaunch?.dispose();
    _appServiceTimer?.cancel();
    _updateReminderTimer?.cancel();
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
    _controller.removeListener(_showHomeFeedback);
    _controller.removeListener(_syncCaptchaDialog);
    _controller.removeListener(_syncAppServicePopup);
    unawaited(_updatePromptSubscription?.cancel());
    _controller.removeListener(_syncScheduleWidgets);
    _controller.removeListener(_syncWidgetLaunchOwner);
    _scheduleWidgetPublisher?.dispose();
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
      _publishScheduleWidgets(immediate: true);
    }
    if (state == AppLifecycleState.resumed && _widgetColdOwner != null)
      unawaited(_takeWidgetLink());
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final enteringBackground = !_wasBackgrounded;
      _wasBackgrounded = true;
      if (enteringBackground && _mobile) {
        unawaited(_attemptAppService(force: true));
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
      _syncAppServicePopup();
      unawaited(_attemptAppService(force: false));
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

  void _showHomeFeedback() {
    if (_disposed || _controller.phase != AppPhase.home) return;
    final error = _controller.error;
    if (error == null || identical(error, _scheduledHomeFeedback)) return;
    _scheduledHomeFeedback = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_scheduledHomeFeedback, error)) {
        _scheduledHomeFeedback = null;
      }
      if (_disposed ||
          _controller.phase != AppPhase.home ||
          !identical(_controller.error, error))
        return;
      if (error.code == UbaaErrorCode.updateRequired) {
        // 门控由应用服务状态和主动操作信号呈现；清掉全局错误以允许下次恢复。
        _controller.clearError();
        return;
      }
      final messenger = _messengerKey.currentState;
      if (messenger == null) return;
      // 首页绘制完成后消费一次，避免各只读来源的刷新反复显示同一提示。
      _controller.recordPresentedError(error);
      _controller.clearError();
      UbaaFeedback.showOn(
        messenger,
        error.message,
        kind: UbaaFeedbackKind.error,
        onDetails: switch (_navigatorKey.currentState?.overlay?.context) {
          final context? => uiErrorDetailsAction(context, error),
          _ => null,
        },
      );
    });
  }

  @override
  Widget build(BuildContext context) => _buildApplication();
}
