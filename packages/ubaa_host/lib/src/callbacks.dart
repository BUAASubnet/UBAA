part of 'ubaa_app_host.dart';

extension _UbaaAppHostCallbacks on _UbaaAppHostState {
  PermissionedPhotoPicker? get _photoPicker {
    final picker = widget.photoPicker;
    final permissions = widget.permissionGateway;
    if (picker == null || !picker.isAvailable || permissions == null) {
      return null;
    }
    return PermissionedPhotoPicker(permissions: permissions, picker: picker);
  }

  PlatformLocationProvider get _locationProvider =>
      PermissionedLocationProvider(
        permissions:
            widget.permissionGateway ?? const UnavailablePermissionGateway(),
        provider:
            widget.locationProvider ?? const UnavailableLocationProvider(),
      );

  Future<WriteCommitResult> _commitWrite(String intentId) async {
    try {
      return await _controller.commitWrite(intentId);
    } on BackendException catch (exception) {
      throw UbaaErrorMapper.fromException(exception);
    } on Object {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.internalError);
    }
  }

  Future<String?> _scanSigninQr() async {
    try {
      return await widget.media.qrScanner.scan();
    } on PlatformQrScanException catch (error) {
      final (code, message) = switch (error.failure) {
        PlatformQrScanFailure.unavailable => (
          UbaaErrorCode.unsupported,
          '当前设备暂时无法扫码',
        ),
        PlatformQrScanFailure.imageTooLarge => (
          UbaaErrorCode.invalidInput,
          '请选择不超过 16 MiB 的 PNG 或 JPEG 图片',
        ),
        PlatformQrScanFailure.unreadableImage => (
          UbaaErrorCode.invalidInput,
          '无法读取所选图片，请重新选择',
        ),
        PlatformQrScanFailure.invalidQrImage => (
          UbaaErrorCode.invalidInput,
          '无法从图片识别二维码，请选择二维码清晰的 PNG 或 JPEG 图片',
        ),
      };
      throw UiError(code: code, title: '无法扫码', message: message);
    }
  }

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
    theme: UbaaTheme.light(accent: _accent),
    darkTheme: UbaaTheme.dark(accent: _accent),
    themeMode: _themeMode,
    home: _readyController == null
        ? _buildStartupHome()
        : _HostPhaseHome(
            controller: _controller,
            gradeWatch: _gradeWatch,
            buildLogin: _buildLoginView,
            buildShell: _buildMainShell,
          ),
  );

  SigninDetailAccess _signinAccess(LocalDataOwnerScope owner) {
    final canScan = _controller.canScanSignin;
    final canFetch = _controller.canFetchSigninQr;
    final canCheck = _controller.canCheckSigninStatus;
    final canSave = widget.media.galleryImageSaver.isAvailable;
    final qrScanner = widget.media.qrScanner;
    final saver = widget.media.galleryImageSaver;
    final key = (owner, canScan, canFetch, canCheck, canSave, qrScanner, saver);
    final cached = _callbackCache.signin;
    if (cached != null && cached.key == key) return cached.value;
    final value = SigninDetailAccess(
      scan: canScan
          ? (target, confirmMismatch) async {
              try {
                owner.checkCurrent();
              } on BackendException catch (error) {
                throw UbaaErrorMapper.fromException(error);
              }
              return _controller.scanSignin(
                actionTarget: target,
                scan: _scanSigninQr,
                confirmMismatch: confirmMismatch,
              );
            }
          : null,
      fetchQr: canFetch
          ? (courseId, offset) async {
              owner.checkCurrent();
              return (await _controller.fetchSigninQr(
                courseId,
                offset,
              )).content;
            }
          : null,
      checkStatus: canCheck
          ? (courseId) {
              owner.checkCurrent();
              return _controller.checkSigninSigned(courseId);
            }
          : null,
      saveQr: canSave
          ? (png, name) async {
              owner.checkCurrent();
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            }
          : null,
    );
    _callbackCache.signin = (key: key, value: value);
    return value;
  }

  String? get _connectionStatus {
    if (!_controller.networkOnline) return '网络已断开，当前页面会保留';
    if (!_controller.usesLocalRecovery) return null;
    return switch (_controller.sessionRecoveryStatus) {
      // 恢复中并入标题栏的“更新中”，不显示断网图标，避免反复闪烁。
      SessionRecoveryStatus.idle || SessionRecoveryStatus.restoring => null,
      SessionRecoveryStatus.needsLogin => '需要登录，当前页面会保留',
      SessionRecoveryStatus.unavailable => '暂时无法更新，请稍后重试',
      SessionRecoveryStatus.ready =>
        _controller.localCacheError == null ? null : '当前内容可在线查看，本机保存暂不可用',
      SessionRecoveryStatus.signedOut => null,
    };
  }

  /// SPOC 附件、我的提交与课件的读取和下载；服务不可用时界面隐藏入口。
  SpocFilesAccess? get _spocFilesAccess {
    final service = _controller.spocFilesService;
    if (service == null) return null;
    final saver = widget.bhpanFileSaver;
    final key = (service, saver);
    final cached = _callbackCache.spocFiles;
    if (cached != null && cached.key == key) return cached.value;
    final delivery = SpocFilesDelivery(service: service, saver: saver);
    final value = SpocFilesAccess(
      service: service,
      downloadFile: delivery.downloadAssignment,
      downloadCourseFile: delivery.downloadCourse,
    );
    _callbackCache.spocFiles = (key: key, value: value);
    return value;
  }

  SpocClassroomAccess? get _spocClassroomAccess {
    final service = _controller.classroomService;
    final files = _controller.spocFilesService;
    if (service == null || files == null) return null;
    final playback = widget.media.videoPlayback;
    final saver = widget.bhpanFileSaver;
    final urlOpener = widget.urlOpener;
    final key = (service, files, playback, saver, urlOpener);
    final cached = _callbackCache.spocClassroom;
    if (cached != null && cached.key == key) return cached.value;
    final value = SpocClassroomAccess(
      service: service,
      courses: files.courses,
      openExternal: (url) =>
          openExternally(url, opener: widget.openExternalUrl),
      playback: playback,
      exportSlides: (slides, {onProgress}) => prepareClassroomSlideExport(
        slides: slides,
        saver: saver,
        onProgress: onProgress,
      ),
    );
    _callbackCache.spocClassroom = (key: key, value: value);
    return value;
  }

  CloudPrintAccess? get _cloudPrintAccess {
    final service = _controller.cloudPrintService;
    if (service == null) return null;
    final cached = _callbackCache.cloudPrint;
    if (cached != null && identical(cached.service, service)) {
      return cached.value;
    }
    const files = SystemCloudPrintFiles();
    final value = CloudPrintAccess(
      service: service,
      pickFiles: files.pick,
      pickFolder: files.pickFolder,
      renderPdf: files.canRenderPdf ? files.renderPdf : null,
      previewPdf: files.canPreviewPdf ? files.previewPdf : null,
    );
    _callbackCache.cloudPrint = (service: service, value: value);
    return value;
  }

  YgdkDetailAccess _ygdkAccess(LocalDataOwnerScope owner) {
    final photoPicker = _photoPicker;
    final canSubmit =
        _controller.hasYgdkSubmissionBackendCapabilities && photoPicker != null;
    final records = _controller.ygdkReadbackState.records;
    final key = (
      owner,
      canSubmit,
      widget.photoPicker,
      widget.permissionGateway,
      records,
    );
    final cached = _callbackCache.ygdk;
    if (cached != null && cached.key == key) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            owner,
            _reminderStore,
            () => _preferenceMigration,
          );
    final value = YgdkDetailAccess(
      recordsReadback: records,
      loadReminder: preferences?.read,
      saveReminder: preferences?.save,
      publishReminder: _controller.setHomeReminder,
      prepareSubmit: canSubmit ? _controller.prepareYgdkWrite : null,
      pickPhoto: canSubmit ? photoPicker.pickPhoto : null,
      capturePhoto: canSubmit && photoPicker.canCapturePhoto
          ? photoPicker.capturePhoto
          : null,
      refreshAfterWrite: canSubmit ? _controller.refreshYgdkAfterWrite : null,
    );
    _callbackCache.ygdk = (key: key, value: value);
    return value;
  }

  CgyyDetailAccess _cgyyAccess(LocalDataOwnerScope owner) {
    final cached = _callbackCache.cgyy;
    if (cached != null && identical(cached.owner, owner)) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            owner,
            _cgyyDefaultsStore,
            () => _preferenceMigration,
          );
    final value = CgyyDetailAccess(
      openLockDisplay: _controller.openLockDisplay,
      readLockDisplay: _controller.readLockDisplay,
      loadPurposes: _callbackCache.loadCgyyPurposes(
        (force) => _controller.loadCgyyPurposes(forceRefresh: force),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      prepareCancel: _controller.prepareCgyyCancelWrite,
      prepareSubmit: _controller.prepareCgyySubmitWrite,
    );
    _callbackCache.cgyy = (owner: owner, value: value);
    return value;
  }

  _OwnerBundle _ownerBundle() {
    final current = _controller.localDataOwnerScope;
    final user = _controller.user;
    final key = (
      current.accountKey,
      _controller.cacheAccountId,
      user?.accountScope,
      user?.schoolId,
      user?.username,
      _controller.businessCacheEpoch,
      _homeSessionEpoch,
    );
    final cached = _callbackCache.ownerBundle;
    if (cached != null && cached.key == key) {
      var ownerValid = true;
      try {
        cached.owner.checkCurrent();
      } on BackendException {
        ownerValid = false;
      }
      if (ownerValid) return cached;
    }
    final empty = current.accountKey.isEmpty;
    final bundle = _OwnerBundle(
      key: key,
      owner: current,
      onSavePlacePreference: empty
          ? null
          : (placeKey, value) => _savePlace(current, placeKey, value),
      onLoadBykcFilters: empty ? null : () => _readBykcFilters(current),
      onSaveBykcFilters: empty
          ? null
          : (value) => _saveBykcFilters(current, value),
      onLoadRecentFeatures: empty ? null : () => _readRecentFeatures(current),
      onSaveRecentFeatures: empty
          ? null
          : (value) => _saveRecentFeatures(current, value),
      onLogout: () => _logoutLocalOwner(current),
      onLogoutAndClearAccount: () => _logoutAndClearLocalData(current),
    );
    _callbackCache.ownerBundle = bundle;
    return bundle;
  }

  Widget _buildMainShell() {
    _syncHomeFrameCallback();
    final hasEvaluationSubmissionCapabilities =
        _controller.hasEvaluationSubmissionBackendCapabilities;
    final ownerBundle = _ownerBundle();
    final localOwner = ownerBundle.owner;
    final appInfo = _callbackCache.resolveAppInfo(widget.appInformation);
    final spocFiles = _spocFilesAccess;
    final spocClassroom = _spocClassroomAccess;
    final assignmentAccess = _callbackCache.resolveAssignmentAccess(
      spocFiles,
      spocClassroom,
      _controller.prepareSpocSubmitAssignment,
      _pickSpocSubmitFile,
    );
    final agendaAccess = _callbackCache.resolveAgendaAccess(
      service: _controller.agenda,
      failure: _controller.localAgendaFailure,
      term: _controller.currentAgendaTerm,
      onChanged: _controller.notifyAgendaChanged,
      prepareSync: _controller.prepareAgendaSync,
      ensureSchedule: _controller.canSaveScheduleSemester
          ? _controller.ensureAgendaSchedule
          : null,
      saver: widget.agendaFileSaver,
    );
    final examAccess = _callbackCache.resolveExamAccess(
      _controller.loadAcademicTerms,
    );
    final scheduleAccess = _callbackCache.resolveScheduleAccess(
      imports: _controller.scheduleImports,
      canSave: _controller.canSaveScheduleSemester,
      loadTerms: _controller.loadAcademicTerms,
      loadWeeks: _controller.loadAcademicWeeks,
      onSave: _controller.saveScheduleSemester,
      onCancelImport: _controller.cancelScheduleImport,
    );
    final gradesAccess = _callbackCache.resolveGradesAccess(
      loadAllGrades: _controller.loadAllGrades,
      scoreNotice: _gradeWatch.notice,
      checkRoute: _gradeWatch.checkedRoute,
      consumeNotice: _gradeWatch.consumeNotice,
    );
    final appearance = _callbackCache.resolveAppearance(
      themeMode: _themeMode,
      accent: _accent,
      onThemeModeChanged: _setThemeMode,
      onAccentChanged: _setAccent,
    );
    final libbookAccess = _callbackCache.resolveLibbookAccess(
      prepareReserve: _controller.prepareLibbookReserveWrite,
      prepareCancel: _controller.prepareLibbookCancelWrite,
    );
    final evaluationAccess = _callbackCache.resolveEvaluationAccess(
      canPrepare: hasEvaluationSubmissionCapabilities,
      prepareWrite: _controller.prepareEvaluationWrite,
    );
    return UbaaMainShell(
      key: _shellKey,
      courseHub: _courseHub,
      onNeedCourseHub: _courseHub.ensureLoaded,
      onLeaveCourseHub: _courseHub.leave,
      onRefreshCourseHub: _courseHub.refresh,
      onSetJudgeLink: _courseHub.setJudgeLink,
      agendaSchoolRoute: _controller.currentAgendaRoute,
      agenda: agendaAccess,
      placePreferences: _placePreferences,
      onSavePlacePreference: ownerBundle.onSavePlacePreference,
      ihomeService: _controller.ihomeService,
      healthCloudRead: _controller.healthCloudRead,
      financeService: _controller.financeService,
      campusAccountService: _controller.campusAccountService,
      bhpanService: _controller.bhpanService,
      assignmentAccess: assignmentAccess,
      cloudPrintService: _cloudPrintAccess,
      onPickBhpanFile: widget.bhpanFilePicker.pick,
      onPickBhpanDownload: widget.bhpanFileSaver.select,
      onBhpanDeliveryFailure: _controller.recordBhpanDeliveryFailure,
      onPreviewBhpanFile: widget.bhpanFilePreviewer.isAvailable
          ? widget.bhpanFilePreviewer.select
          : null,
      connectionStatus: _connectionStatus,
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
          ? _showInPlaceLogin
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
      onClearBusinessCache: _clearCacheAndWidgets,
      examAccess: examAccess,
      scheduleAccess: scheduleAccess,
      gradesAccess: gradesAccess,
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
      ygdkAccess: _ygdkAccess(localOwner),
      routePolicy: _controller.loginForm.routePolicy,
      activeRoutes: _controller.activeRoutes,
      onReadDiagnostics: _controller.exportDiagnostics,
      writeState: _controller.writeCoordinator.state,
      onRunWritePrepare: _controller.writeCoordinator.prepareForUi,
      onCancelWrite: _controller.writeCoordinator.cancelForUi,
      onConfirmWrite: _controller.writeCoordinator.confirmForUi,
      initialDestination: widget.initialDestination,
      appService: _appServiceControls,
      appNotices: _appServiceNotices,
      onRefresh: _controller.refreshSchoolAgenda,
      onRetryFeature: _controller.retryFeature,
      cgyyAccess: _cgyyAccess(localOwner),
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
          locate: () => _locationProvider.currentLocation(),
        ),
      ),
      signinAccess: _signinAccess(localOwner),
      libbookAccess: libbookAccess,
      onPrepareLibraryLoanRenewWrite: _controller.canPrepareLibraryLoanRenew
          ? _controller.prepareLibraryLoanRenew
          : null,
      evaluationAccess: evaluationAccess,
      onDiscardWriteIntent: _controller.discardWriteIntent,
      onCommitWrite: _commitWrite,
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

enum _HostPhaseBucket { splash, login, home }

class _HostPhaseHome extends StatefulWidget {
  const _HostPhaseHome({
    required this.controller,
    required this.gradeWatch,
    required this.buildLogin,
    required this.buildShell,
  });

  final AppController controller;
  final GradeScoreWatch gradeWatch;
  final Widget Function() buildLogin;
  final Widget Function() buildShell;

  @override
  State<_HostPhaseHome> createState() => _HostPhaseHomeState();
}

class _HostPhaseHomeState extends State<_HostPhaseHome> {
  late _HostPhaseBucket _bucket;
  GradeScoreNotice? _lastNotice;
  ConnectionMode? _lastCheckedRoute;

  static _HostPhaseBucket _bucketFor(AppPhase phase) => switch (phase) {
    AppPhase.splash || AppPhase.checkingSession => _HostPhaseBucket.splash,
    AppPhase.login || AppPhase.loggingIn => _HostPhaseBucket.login,
    AppPhase.home => _HostPhaseBucket.home,
  };

  @override
  void initState() {
    super.initState();
    _bucket = _bucketFor(widget.controller.phase);
    _lastNotice = widget.gradeWatch.notice;
    _lastCheckedRoute = widget.gradeWatch.checkedRoute;
    widget.controller.addListener(_onControllerChanged);
    widget.gradeWatch.addListener(_onGradeWatchChanged);
  }

  @override
  void didUpdateWidget(covariant _HostPhaseHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _bucket = _bucketFor(widget.controller.phase);
    }
    if (!identical(oldWidget.gradeWatch, widget.gradeWatch)) {
      oldWidget.gradeWatch.removeListener(_onGradeWatchChanged);
      widget.gradeWatch.addListener(_onGradeWatchChanged);
      _lastNotice = widget.gradeWatch.notice;
      _lastCheckedRoute = widget.gradeWatch.checkedRoute;
    }
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final next = _bucketFor(widget.controller.phase);
    if (next == _HostPhaseBucket.splash && _bucket == _HostPhaseBucket.splash) {
      return;
    }
    setState(() => _bucket = next);
  }

  void _onGradeWatchChanged() {
    if (!mounted) return;
    final notice = widget.gradeWatch.notice;
    final route = widget.gradeWatch.checkedRoute;
    if (notice == _lastNotice && route == _lastCheckedRoute) return;
    _lastNotice = notice;
    _lastCheckedRoute = route;
    if (_bucket == _HostPhaseBucket.home) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.gradeWatch.removeListener(_onGradeWatchChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_bucket) {
    _HostPhaseBucket.splash => const UbaaSplashView(),
    _HostPhaseBucket.login => widget.buildLogin(),
    _HostPhaseBucket.home => widget.buildShell(),
  };
}

class _OwnerBundle {
  const _OwnerBundle({
    required this.key,
    required this.owner,
    required this.onSavePlacePreference,
    required this.onLoadBykcFilters,
    required this.onSaveBykcFilters,
    required this.onLoadRecentFeatures,
    required this.onSaveRecentFeatures,
    required this.onLogout,
    required this.onLogoutAndClearAccount,
  });

  final Object key;
  final LocalDataOwnerScope owner;
  final Future<void> Function(String key, String value)? onSavePlacePreference;
  final Future<BykcCourseFilters?> Function()? onLoadBykcFilters;
  final Future<void> Function(BykcCourseFilters)? onSaveBykcFilters;
  final Future<List<FeatureId>> Function()? onLoadRecentFeatures;
  final Future<void> Function(List<FeatureId>)? onSaveRecentFeatures;
  final Future<void> Function() onLogout;
  final Future<void> Function() onLogoutAndClearAccount;
}

class _HostCallbackCache {
  _OwnerBundle? ownerBundle;
  ({Object key, SigninDetailAccess value})? signin;
  ({Object key, YgdkDetailAccess value})? ygdk;
  ({LocalDataOwnerScope owner, CgyyDetailAccess value})? cgyy;
  ({Object key, SpocFilesAccess value})? spocFiles;
  ({Object key, SpocClassroomAccess value})? spocClassroom;
  ({Object service, CloudPrintAccess value})? cloudPrint;
  ({
    SpocFilesAccess? files,
    SpocClassroomAccess? classroom,
    AssignmentDetailAccess value,
  })?
  assignment;
  ({
    AgendaService? service,
    AgendaFailure? failure,
    String term,
    bool hasEnsure,
    AgendaFileSaver saver,
    AgendaAccess value,
  })?
  agenda;
  ExamDetailAccess? exam;
  ({
    Map<String, ScheduleImportState> imports,
    bool canSave,
    ScheduleDetailAccess value,
  })?
  schedule;
  ({GradeScoreNotice? notice, ConnectionMode? route, GradesDetailAccess value})?
  grades;
  ({ThemeMode mode, UbaaAccent accent, UiAppearanceSettings value})? appearance;
  LibbookDetailAccess? libbook;
  ({bool canPrepare, EvaluationDetailAccess value})? evaluation;
  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })?
  appInfo;

  VoidCallback? _reconnect;
  Future<CacheUsageSummary> Function(String)? _readCacheUsage;
  Future<void> Function(FeatureId, FeatureQuery)? _featureQuery;
  Future<WriteIntent> Function(WriteOperation, int)? _prepareBykcWrite;
  BykcSignPreparer? _prepareBykcSignWrite;
  ValueChanged<RoutePolicy>? _routePolicyChanged;
  Future<FeatureResult> Function(bool)? _loadCgyyPurposes;

  void reset() {
    ownerBundle = null;
    signin = null;
    ygdk = null;
    cgyy = null;
    spocFiles = null;
    spocClassroom = null;
    cloudPrint = null;
    assignment = null;
    agenda = null;
    exam = null;
    schedule = null;
    grades = null;
    appearance = null;
    libbook = null;
    evaluation = null;
    appInfo = null;
    _reconnect = null;
    _readCacheUsage = null;
    _featureQuery = null;
    _prepareBykcWrite = null;
    _prepareBykcSignWrite = null;
    _routePolicyChanged = null;
    _loadCgyyPurposes = null;
  }

  Future<FeatureResult> Function(bool) loadCgyyPurposes(
    Future<FeatureResult> Function(bool) builder,
  ) => _loadCgyyPurposes ??= builder;

  VoidCallback resolveReconnect(VoidCallback builder) => _reconnect ??= builder;

  Future<CacheUsageSummary> Function(String) resolveReadCacheUsage(
    Future<CacheUsageSummary> Function(String) builder,
  ) => _readCacheUsage ??= builder;

  Future<void> Function(FeatureId, FeatureQuery) resolveFeatureQuery(
    Future<void> Function(FeatureId, FeatureQuery) builder,
  ) => _featureQuery ??= builder;

  Future<WriteIntent> Function(WriteOperation, int) resolvePrepareBykcWrite(
    Future<WriteIntent> Function(WriteOperation, int) builder,
  ) => _prepareBykcWrite ??= builder;

  BykcSignPreparer resolvePrepareBykcSignWrite(BykcSignPreparer builder) =>
      _prepareBykcSignWrite ??= builder;

  ValueChanged<RoutePolicy> resolveRoutePolicyChanged(
    ValueChanged<RoutePolicy> builder,
  ) => _routePolicyChanged ??= builder;

  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })
  resolveAppInfo(PlatformAppInformation? info) {
    final cached = appInfo;
    if (cached != null && identical(cached.info, info)) return cached;
    final resolved = info ?? SystemAppInformation();
    final next = (
      info: info,
      loadVersion: resolved.version,
      openLink: resolved.open,
    );
    appInfo = next;
    return next;
  }

  AssignmentDetailAccess resolveAssignmentAccess(
    SpocFilesAccess? files,
    SpocClassroomAccess? classroom,
    SpocSubmitPreparer prepare,
    SpocSubmitFilePicker pickFile,
  ) {
    final cached = assignment;
    if (cached != null &&
        identical(cached.files, files) &&
        identical(cached.classroom, classroom)) {
      return cached.value;
    }
    final value = AssignmentDetailAccess(
      files: files,
      classroom: classroom,
      prepare: prepare,
      pickFile: pickFile,
    );
    assignment = (files: files, classroom: classroom, value: value);
    return value;
  }

  AgendaAccess resolveAgendaAccess({
    required AgendaService? service,
    required AgendaFailure? failure,
    required String term,
    required VoidCallback onChanged,
    required AgendaSyncPrepare prepareSync,
    required Future<void> Function()? ensureSchedule,
    required AgendaFileSaver saver,
  }) {
    final hasEnsure = ensureSchedule != null;
    final cached = agenda;
    if (cached != null &&
        identical(cached.service, service) &&
        cached.failure == failure &&
        cached.term == term &&
        cached.hasEnsure == hasEnsure &&
        identical(cached.saver, saver)) {
      return cached.value;
    }
    final value = AgendaAccess(
      service: service,
      failure: failure,
      term: term,
      onChanged: onChanged,
      prepareSync: prepareSync,
      ensureSchedule: ensureSchedule,
      saveFile: (result, name, current) async {
        final saved = await saver.save(result.ics, name, current);
        return switch (saved) {
          AgendaFileResult.saved => '日历文件已保存',
          AgendaFileResult.cancelled => '已取消保存',
          AgendaFileResult.superseded => null,
          AgendaFileResult.savedBeforeScopeChange => null,
        };
      },
    );
    agenda = (
      service: service,
      failure: failure,
      term: term,
      hasEnsure: hasEnsure,
      saver: saver,
      value: value,
    );
    return value;
  }

  ExamDetailAccess resolveExamAccess(
    Future<FeatureResult> Function({FeatureId feature, bool forceRefresh})
    loadTerms,
  ) => exam ??= ExamDetailAccess(
    loadTerms: (forceRefresh) =>
        loadTerms(feature: FeatureId.exam, forceRefresh: forceRefresh),
  );

  ScheduleDetailAccess resolveScheduleAccess({
    required Map<String, ScheduleImportState> imports,
    required bool canSave,
    required Future<FeatureResult> Function({
      FeatureId feature,
      bool forceRefresh,
    })
    loadTerms,
    required Future<FeatureResult> Function(
      String termCode, {
      bool forceRefresh,
    })
    loadWeeks,
    required Future<void> Function(String termCode) onSave,
    required void Function(String termCode) onCancelImport,
  }) {
    final cached = schedule;
    if (cached != null &&
        cached.canSave == canSave &&
        mapEquals(cached.imports, imports)) {
      return cached.value;
    }
    final frozen = Map<String, ScheduleImportState>.unmodifiable(imports);
    final value = ScheduleDetailAccess(
      loadTerms: (forceRefresh) => loadTerms(forceRefresh: forceRefresh),
      loadWeeks: (term, forceRefresh) =>
          loadWeeks(term, forceRefresh: forceRefresh),
      imports: frozen,
      onSave: canSave ? onSave : null,
      onCancelImport: onCancelImport,
    );
    schedule = (imports: frozen, canSave: canSave, value: value);
    return value;
  }

  GradesDetailAccess resolveGradesAccess({
    required Future<GradesAggregate> Function({
      bool forceRefresh,
      void Function(GradesAggregate)? onProgress,
    })
    loadAllGrades,
    required GradeScoreNotice? scoreNotice,
    required ConnectionMode? checkRoute,
    required VoidCallback consumeNotice,
  }) {
    final cached = grades;
    if (cached != null &&
        cached.notice == scoreNotice &&
        cached.route == checkRoute) {
      return cached.value;
    }
    final value = GradesDetailAccess(
      loadAllGrades: (forceRefresh, onProgress) =>
          loadAllGrades(forceRefresh: forceRefresh, onProgress: onProgress),
      scoreNotice: scoreNotice,
      checkRoute: checkRoute,
      consumeNotice: consumeNotice,
    );
    grades = (notice: scoreNotice, route: checkRoute, value: value);
    return value;
  }

  UiAppearanceSettings resolveAppearance({
    required ThemeMode themeMode,
    required UbaaAccent accent,
    required ValueChanged<ThemeMode> onThemeModeChanged,
    required ValueChanged<UbaaAccent> onAccentChanged,
  }) {
    final cached = appearance;
    if (cached != null && cached.mode == themeMode && cached.accent == accent) {
      return cached.value;
    }
    final value = UiAppearanceSettings(
      themeMode: themeMode,
      onThemeModeChanged: onThemeModeChanged,
      accent: accent,
      onAccentChanged: onAccentChanged,
    );
    appearance = (mode: themeMode, accent: accent, value: value);
    return value;
  }

  LibbookDetailAccess resolveLibbookAccess({
    required Future<WriteIntent> Function(LibbookReserveAction) prepareReserve,
    required Future<WriteIntent> Function(LibbookCancelAction) prepareCancel,
  }) => libbook ??= LibbookDetailAccess(
    prepareReserve: prepareReserve,
    prepareCancel: prepareCancel,
  );

  EvaluationDetailAccess resolveEvaluationAccess({
    required bool canPrepare,
    required Future<WriteIntent> Function(List<EvaluationSubmitTarget>)
    prepareWrite,
  }) {
    final cached = evaluation;
    if (cached != null && cached.canPrepare == canPrepare) return cached.value;
    final value = EvaluationDetailAccess(
      prepareWrite: canPrepare ? prepareWrite : null,
    );
    evaluation = (canPrepare: canPrepare, value: value);
    return value;
  }
}
