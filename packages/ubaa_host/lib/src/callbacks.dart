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

  SigninDetailAccess _signinAccess(LocalDataOwnerScope owner) =>
      SigninDetailAccess(
        scan: _controller.canScanSignin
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
        fetchQr: _controller.canFetchSigninQr
            ? (courseId, offset) async {
                owner.checkCurrent();
                return (await _controller.fetchSigninQr(
                  courseId,
                  offset,
                )).content;
              }
            : null,
        checkStatus: _controller.canCheckSigninStatus
            ? (courseId) {
                owner.checkCurrent();
                return _controller.checkSigninSigned(courseId);
              }
            : null,
        saveQr: widget.media.galleryImageSaver.isAvailable
            ? (png, name) async {
                owner.checkCurrent();
                final result = await widget.media.galleryImageSaver.save(
                  png,
                  name: name,
                );
                return result == GalleryImageSaveResult.saved;
              }
            : null,
      );

  Widget _buildApplication() => AnimatedBuilder(
    animation: Listenable.merge([_controller, _gradeWatch]),
    builder: (context, _) => MaterialApp(
      builder: (context, child) => UiDiagnosticsScope(
        openFeedback: () => (widget.appInformation ?? SystemAppInformation())
            .open(AppLink.feedback),
        exportReport: (summary) => widget.diagnosticReportExporter.export(
          _controller.exportFullDiagnostics(summary: summary),
        ),
        exportLabel: widget.diagnosticReportExporter.supportsSharing
            ? '分享完整诊断'
            : '保存完整诊断',
        child: AccountScopeScope(
          controls: AccountScopeControls(
            scope: _controller.accountScope,
            onCampusPreferenceChanged: _campusPreferenceChanged,
          ),
          child: child!,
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
      home: _buildHome(),
    ),
  );

  Widget _buildHome() => switch (_controller.phase) {
    AppPhase.splash || AppPhase.checkingSession => const UbaaSplashView(),
    AppPhase.login || AppPhase.loggingIn => _buildLoginView(),
    AppPhase.home => _buildMainShell(),
  };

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
    final delivery = SpocFilesDelivery(
      service: service,
      saver: widget.bhpanFileSaver,
    );
    return SpocFilesAccess(
      service: service,
      downloadFile: delivery.downloadAssignment,
      downloadCourseFile: delivery.downloadCourse,
    );
  }

  SpocClassroomAccess? get _spocClassroomAccess {
    final service = _controller.classroomService;
    final files = _controller.spocFilesService;
    if (service == null || files == null) return null;
    return SpocClassroomAccess(
      service: service,
      courses: files.courses,
      openExternal: (url) =>
          openExternally(url, opener: widget.openExternalUrl),
      playback: widget.media.videoPlayback,
      exportSlides: (slides) => prepareClassroomSlideExport(
        slides: slides,
        saver: widget.bhpanFileSaver,
      ),
    );
  }

  CloudPrintAccess? get _cloudPrintAccess {
    final service = _controller.cloudPrintService;
    if (service == null) return null;
    const files = SystemCloudPrintFiles();
    return CloudPrintAccess(
      service: service,
      pickFiles: files.pick,
      pickFolder: files.pickFolder,
      renderPdf: files.canRenderPdf ? files.renderPdf : null,
      previewPdf: files.canPreviewPdf ? files.previewPdf : null,
    );
  }

  YgdkDetailAccess _ygdkAccess(LocalDataOwnerScope owner) {
    final photoPicker = _photoPicker;
    final canSubmit =
        _controller.hasYgdkSubmissionBackendCapabilities && photoPicker != null;
    final preferences = owner.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            owner,
            _reminderStore,
            () => _preferenceMigration,
          );
    return YgdkDetailAccess(
      recordsReadback: _controller.ygdkReadbackState.records,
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
  }

  CgyyDetailAccess _cgyyAccess(LocalDataOwnerScope owner) {
    final preferences = owner.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            owner,
            _cgyyDefaultsStore,
            () => _preferenceMigration,
          );
    return CgyyDetailAccess(
      openLockDisplay: _controller.openLockDisplay,
      readLockDisplay: _controller.readLockDisplay,
      loadPurposes: (force) =>
          _controller.loadCgyyPurposes(forceRefresh: force),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      prepareCancel: _controller.prepareCgyyCancelWrite,
      prepareSubmit: _controller.prepareCgyySubmitWrite,
    );
  }

  Widget _buildMainShell() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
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
    final hasEvaluationSubmissionCapabilities =
        _controller.hasEvaluationSubmissionBackendCapabilities;
    final localOwner = _controller.localDataOwnerScope;
    final appInformation = widget.appInformation ?? SystemAppInformation();
    return UbaaMainShell(
      key: _shellKey,
      courseHub: _courseHub,
      onNeedCourseHub: _courseHub.ensureLoaded,
      onLeaveCourseHub: _courseHub.leave,
      onRefreshCourseHub: _courseHub.refresh,
      onSetJudgeLink: _courseHub.setJudgeLink,
      agendaSchoolRoute: _controller.currentAgendaRoute,
      agenda: AgendaAccess(
        service: _controller.agenda,
        failure: _controller.localAgendaFailure,
        term: _controller.currentAgendaTerm,
        onChanged: _controller.notifyAgendaChanged,
        prepareSync: _controller.prepareAgendaSync,
        ensureSchedule: _controller.canSaveScheduleSemester
            ? _controller.ensureAgendaSchedule
            : null,
        saveFile: (result, name, current) async {
          final saved = await widget.agendaFileSaver.save(
            result.ics,
            name,
            current,
          );
          return switch (saved) {
            AgendaFileResult.saved => '日历文件已保存',
            AgendaFileResult.cancelled => '已取消保存',
            AgendaFileResult.superseded => null,
            AgendaFileResult.savedBeforeScopeChange => null,
          };
        },
      ),
      placePreferences: _placePreferences,
      onSavePlacePreference: localOwner.accountKey.isEmpty
          ? null
          : (key, value) => _savePlace(localOwner, key, value),
      ihomeService: _controller.ihomeService,
      healthCloudRead: _controller.healthCloudRead,
      financeService: _controller.financeService,
      campusAccountService: _controller.campusAccountService,
      bhpanService: _controller.bhpanService,
      assignmentAccess: AssignmentDetailAccess(
        files: _spocFilesAccess,
        classroom: _spocClassroomAccess,
        prepare: _controller.prepareSpocSubmitAssignment,
        pickFile: _pickSpocSubmitFile,
      ),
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
      onReconnect: () => unawaited(_controller.recoverSession()),
      onCompleteLogin:
          _controller.sessionRecoveryStatus == SessionRecoveryStatus.needsLogin
          ? _showInPlaceLogin
          : null,
      onLoadAppVersion: appInformation.version,
      onOpenAppLink: appInformation.open,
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
      onReadCacheUsage: (id) => _controller.cacheUsage(accountId: id),
      onClearBusinessCache: _clearCacheAndWidgets,
      examAccess: ExamDetailAccess(
        loadTerms: (forceRefresh) => _controller.loadAcademicTerms(
          feature: FeatureId.exam,
          forceRefresh: forceRefresh,
        ),
      ),
      scheduleAccess: ScheduleDetailAccess(
        loadTerms: (forceRefresh) =>
            _controller.loadAcademicTerms(forceRefresh: forceRefresh),
        loadWeeks: (term, forceRefresh) =>
            _controller.loadAcademicWeeks(term, forceRefresh: forceRefresh),
        imports: _controller.scheduleImports,
        onSave: _controller.canSaveScheduleSemester
            ? _controller.saveScheduleSemester
            : null,
        onCancelImport: _controller.cancelScheduleImport,
      ),
      gradesAccess: GradesDetailAccess(
        loadAllGrades: (forceRefresh, onProgress) => _controller.loadAllGrades(
          forceRefresh: forceRefresh,
          onProgress: onProgress,
        ),
        scoreNotice: _gradeWatch.notice,
        checkRoute: _gradeWatch.checkedRoute,
        consumeNotice: _gradeWatch.consumeNotice,
      ),
      appearance: UiAppearanceSettings(
        themeMode: _themeMode,
        onThemeModeChanged: _setThemeMode,
        accent: _accent,
        onAccentChanged: _setAccent,
      ),
      user: _controller.displayUser,
      snapshots: _controller.snapshots,
      homeState: _controller.homeState,
      onHomeVisibilityChanged: _controller.setHomeVisible,
      onFeatureOpened: _controller.recordFeatureOpened,
      onRefreshHome: _controller.refreshHomePage,
      onRetryHomeSource: _controller.retryHomeSource,
      agendaEpoch: _controller.agendaProjectionEpoch,
      onLoadBykcFilters: localOwner.accountKey.isEmpty
          ? null
          : () => _readBykcFilters(localOwner),
      onSaveBykcFilters: localOwner.accountKey.isEmpty
          ? null
          : (value) => _saveBykcFilters(localOwner, value),
      onLoadRecentFeatures: localOwner.accountKey.isEmpty
          ? null
          : () => _readRecentFeatures(localOwner),
      onSaveRecentFeatures: localOwner.accountKey.isEmpty
          ? null
          : (value) => _saveRecentFeatures(localOwner, value),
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
      onFeatureQuery: (feature, query) {
        return _controller.refreshFeatureQuery(feature, query);
      },
      onPrepareBykcWrite: (operation, courseId) =>
          _controller.prepareBykcWrite(operation, courseId),
      onPrepareBykcSignWrite: (action) => _controller.prepareBykcSignAction(
        action,
        locate: () => _locationProvider.currentLocation(),
      ),
      signinAccess: _signinAccess(localOwner),
      libbookAccess: LibbookDetailAccess(
        prepareReserve: _controller.prepareLibbookReserveWrite,
        prepareCancel: _controller.prepareLibbookCancelWrite,
      ),
      onPrepareLibraryLoanRenewWrite: _controller.canPrepareLibraryLoanRenew
          ? _controller.prepareLibraryLoanRenew
          : null,
      evaluationAccess: EvaluationDetailAccess(
        prepareWrite: hasEvaluationSubmissionCapabilities
            ? _controller.prepareEvaluationWrite
            : null,
      ),
      onDiscardWriteIntent: _controller.discardWriteIntent,
      onCommitWrite: _commitWrite,
      onLogout: () => _logoutLocalOwner(localOwner),
      onLogoutAndClearAccount: () => _logoutAndClearLocalData(localOwner),
      onRoutePolicyChanged: (value) {
        if (value == _controller.loginForm.routePolicy &&
            !_controller.hasQueuedRouteSelection)
          return;
        unawaited(_controller.setRoutePolicy(value));
      },
    );
  }
}
