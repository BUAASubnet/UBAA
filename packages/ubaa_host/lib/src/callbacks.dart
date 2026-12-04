part of 'ubaa_app_host.dart';

extension _UbaaAppHostCallbacks on _UbaaAppHostState {
  PermissionedPhotoPicker? get _photoPicker {
    final picker = widget.media.photoPicker;
    final permissions = widget.media.permissionGateway;
    if (picker == null || !picker.isAvailable || permissions == null) {
      return null;
    }
    return PermissionedPhotoPicker(permissions: permissions, picker: picker);
  }

  PlatformLocationProvider get _locationProvider =>
      PermissionedLocationProvider(
        permissions:
            widget.media.permissionGateway ??
            const UnavailablePermissionGateway(),
        provider:
            widget.media.locationProvider ??
            const UnavailableLocationProvider(),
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
      widget.media.photoPicker,
      widget.media.permissionGateway,
      records,
    );
    final cached = _callbackCache.ygdk;
    if (cached != null && cached.key == key) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            owner,
            _stores.reminder,
            () => _localData.preferenceMigration,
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
            _stores.cgyyDefaults,
            () => _localData.preferenceMigration,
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

  OwnerBundle _ownerBundle() {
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
    final bundle = OwnerBundle(
      key: key,
      owner: current,
      onSavePlacePreference: empty
          ? null
          : (placeKey, value) => _places.save(current, placeKey, value),
      onLoadBykcFilters: empty
          ? null
          : () => _localData.readBykcFilters(current),
      onSaveBykcFilters: empty
          ? null
          : (value) => _localData.saveBykcFilters(current, value),
      onLoadRecentFeatures: empty
          ? null
          : () => _localData.readRecentFeatures(current),
      onSaveRecentFeatures: empty
          ? null
          : (value) => _localData.saveRecentFeatures(current, value),
      onLogout: () => _localData.logoutLocalOwner(current),
      onLogoutAndClearAccount: () =>
          _localData.logoutAndClearLocalData(current),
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
      () => pickSpocSubmitFile(widget.bhpanFilePicker),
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
      themeMode: _appearance.themeMode,
      accent: _appearance.accent,
      onThemeModeChanged: _appearance.setThemeMode,
      onAccentChanged: _appearance.setAccent,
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
      placePreferences: _places.values,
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
