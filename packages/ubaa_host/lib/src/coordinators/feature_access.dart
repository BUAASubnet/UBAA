import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
import '../host_config.dart';
import '../local_data.dart';
import '../spoc_files.dart';
import 'host_stores.dart';

/// 宿主当前 widget 提供的外部能力与配置快照。
final class HostFeatureInputs {
  const HostFeatureInputs({
    required this.media,
    required this.agendaFileSaver,
    required this.bhpanFilePicker,
    required this.bhpanFileSaver,
    required this.bhpanFilePreviewer,
    required this.appInformation,
    required this.urlOpener,
    required this.openExternalUrl,
  });

  final UbaaHostMedia media;
  final AgendaFileSaver agendaFileSaver;
  final BhpanFilePicker bhpanFilePicker;
  final BhpanFileSaver bhpanFileSaver;
  final BhpanFilePreviewer bhpanFilePreviewer;
  final PlatformAppInformation? appInformation;
  final Future<bool> Function(Uri url)? urlOpener;
  final Future<bool> Function(Uri url) openExternalUrl;
}

/// 宿主与主界面各功能模块的 Access、缓存与本地数据接线器。
final class HostFeatureAccess {
  HostFeatureAccess({
    required AppController controller,
    required HostCallbackCache cache,
    required HostFeatureInputs Function() inputs,
    required HostLocalData Function() localData,
    required HostStores Function() stores,
    required Future<void> Function(LocalDataOwnerScope, String, String)
    savePlace,
    required int Function() homeSessionEpoch,
    required GradeScoreWatch Function() gradeWatch,
  }) : _controller = controller,
       _cache = cache,
       _inputs = inputs,
       _localData = localData,
       _stores = stores,
       _savePlace = savePlace,
       _homeSessionEpoch = homeSessionEpoch,
       _gradeWatch = gradeWatch;

  final AppController _controller;
  final HostCallbackCache _cache;
  final HostFeatureInputs Function() _inputs;
  final HostLocalData Function() _localData;
  final HostStores Function() _stores;
  final Future<void> Function(LocalDataOwnerScope, String, String) _savePlace;
  final int Function() _homeSessionEpoch;
  final GradeScoreWatch Function() _gradeWatch;

  PermissionedPhotoPicker? get photoPicker {
    final media = _inputs().media;
    final picker = media.photoPicker;
    final permissions = media.permissionGateway;
    if (picker == null || !picker.isAvailable || permissions == null) {
      return null;
    }
    return PermissionedPhotoPicker(permissions: permissions, picker: picker);
  }

  PlatformLocationProvider get locationProvider {
    final media = _inputs().media;
    return PermissionedLocationProvider(
      permissions:
          media.permissionGateway ?? const UnavailablePermissionGateway(),
      provider: media.locationProvider ?? const UnavailableLocationProvider(),
    );
  }

  Future<WriteCommitResult> commitWrite(String intentId) async {
    try {
      return await _controller.commitWrite(intentId);
    } on BackendException catch (exception) {
      throw UbaaErrorMapper.fromException(exception);
    } on Object {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.internalError);
    }
  }

  Future<String?> scanSigninQr() async {
    try {
      return await _inputs().media.qrScanner.scan();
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

  SigninDetailAccess signinAccess(LocalDataOwnerScope owner) {
    final media = _inputs().media;
    final canScan = _controller.canScanSignin;
    final canFetch = _controller.canFetchSigninQr;
    final canCheck = _controller.canCheckSigninStatus;
    final canSave = media.galleryImageSaver.isAvailable;
    final qrScanner = media.qrScanner;
    final saver = media.galleryImageSaver;
    final key = (owner, canScan, canFetch, canCheck, canSave, qrScanner, saver);
    final cached = _cache.signin;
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
                scan: scanSigninQr,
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
    _cache.signin = (key: key, value: value);
    return value;
  }

  String? get connectionStatus {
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
  SpocFilesAccess? get spocFilesAccess {
    final service = _controller.spocFilesService;
    if (service == null) return null;
    final saver = _inputs().bhpanFileSaver;
    final key = (service, saver);
    final cached = _cache.spocFiles;
    if (cached != null && cached.key == key) return cached.value;
    final delivery = SpocFilesDelivery(service: service, saver: saver);
    final value = SpocFilesAccess(
      service: service,
      downloadFile: delivery.downloadAssignment,
      downloadCourseFile: delivery.downloadCourse,
    );
    _cache.spocFiles = (key: key, value: value);
    return value;
  }

  SpocClassroomAccess? get spocClassroomAccess {
    final service = _controller.classroomService;
    final files = _controller.spocFilesService;
    if (service == null || files == null) return null;
    final currentInputs = _inputs();
    final playback = currentInputs.media.videoPlayback;
    final saver = currentInputs.bhpanFileSaver;
    final urlOpener = currentInputs.urlOpener;
    final key = (service, files, playback, saver, urlOpener);
    final cached = _cache.spocClassroom;
    if (cached != null && cached.key == key) return cached.value;
    final value = SpocClassroomAccess(
      service: service,
      courses: files.courses,
      openExternal: (url) =>
          openExternally(url, opener: currentInputs.openExternalUrl),
      playback: playback,
      exportSlides: (slides, {onProgress}) => prepareClassroomSlideExport(
        slides: slides,
        saver: saver,
        onProgress: onProgress,
      ),
    );
    _cache.spocClassroom = (key: key, value: value);
    return value;
  }

  CloudPrintAccess? get cloudPrintAccess {
    final service = _controller.cloudPrintService;
    if (service == null) return null;
    final cached = _cache.cloudPrint;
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
    _cache.cloudPrint = (service: service, value: value);
    return value;
  }

  YgdkDetailAccess ygdkAccess(LocalDataOwnerScope owner) {
    final picker = photoPicker;
    final canSubmit =
        _controller.hasYgdkSubmissionBackendCapabilities && picker != null;
    final records = _controller.ygdkReadbackState.records;
    final media = _inputs().media;
    final key = (
      owner,
      canSubmit,
      media.photoPicker,
      media.permissionGateway,
      records,
    );
    final cached = _cache.ygdk;
    if (cached != null && cached.key == key) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            owner,
            _stores().reminder,
            () => _localData().preferenceMigration,
          );
    final value = YgdkDetailAccess(
      recordsReadback: records,
      loadReminder: preferences?.read,
      saveReminder: preferences?.save,
      publishReminder: _controller.setHomeReminder,
      prepareSubmit: canSubmit ? _controller.prepareYgdkWrite : null,
      pickPhoto: canSubmit ? picker.pickPhoto : null,
      capturePhoto: canSubmit && picker.canCapturePhoto
          ? picker.capturePhoto
          : null,
      refreshAfterWrite: canSubmit ? _controller.refreshYgdkAfterWrite : null,
    );
    _cache.ygdk = (key: key, value: value);
    return value;
  }

  CgyyDetailAccess cgyyAccess(LocalDataOwnerScope owner) {
    final cached = _cache.cgyy;
    final canWrite = _controller.canPrepareHangzhouCgyyWrite;
    if (cached != null &&
        identical(cached.owner, owner) &&
        (cached.value.hangzhou != null) == canWrite)
      return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            owner,
            _stores().cgyyDefaults,
            () => _localData().preferenceMigration,
          );
    final value = CgyyDetailAccess(
      hangzhou: canWrite
          ? HangzhouCgyyShellPreparers(
              loadCaptcha: _controller.loadHangzhouCgyyCaptcha,
              submit: _controller.prepareHangzhouCgyySubmitWrite,
              cancel: _controller.prepareHangzhouCgyyCancelWrite,
            )
          : null,
      openLockDisplay: _controller.openLockDisplay,
      readLockDisplay: _controller.readLockDisplay,
      loadPurposes: _cache.loadCgyyPurposes(
        (force) => _controller.loadCgyyPurposes(forceRefresh: force),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      prepareCancel: _controller.prepareCgyyCancelWrite,
      prepareSubmit: _controller.prepareCgyySubmitWrite,
    );
    _cache.cgyy = (owner: owner, value: value);
    return value;
  }

  OwnerBundle ownerBundle() {
    final current = _controller.localDataOwnerScope;
    final user = _controller.user;
    final key = (
      current.accountKey,
      _controller.cacheAccountId,
      user?.accountScope,
      user?.schoolId,
      user?.username,
      _controller.businessCacheEpoch,
      _homeSessionEpoch(),
    );
    final cached = _cache.ownerBundle;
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
    final localData = _localData();
    final bundle = OwnerBundle(
      key: key,
      owner: current,
      onSavePlacePreference: empty
          ? null
          : (placeKey, value) => _savePlace(current, placeKey, value),
      onLoadBykcFilters: empty
          ? null
          : () => localData.readBykcFilters(current),
      onSaveBykcFilters: empty
          ? null
          : (value) => localData.saveBykcFilters(current, value),
      onLoadRecentFeatures: empty
          ? null
          : () => localData.readRecentFeatures(current),
      onSaveRecentFeatures: empty
          ? null
          : (value) => localData.saveRecentFeatures(current, value),
      onLogout: () => localData.logoutLocalOwner(current),
      onLogoutAndClearAccount: () => localData.logoutAndClearLocalData(current),
    );
    _cache.ownerBundle = bundle;
    return bundle;
  }

  ({
    PlatformAppInformation? info,
    Future<String?> Function() loadVersion,
    Future<bool> Function(AppLink) openLink,
  })
  get appInfo => _cache.resolveAppInfo(_inputs().appInformation);

  AssignmentDetailAccess get assignmentAccess => _cache.resolveAssignmentAccess(
    spocFilesAccess,
    spocClassroomAccess,
    _controller.prepareSpocSubmitAssignment,
    () => pickSpocSubmitFile(_inputs().bhpanFilePicker),
  );

  AgendaAccess get agendaAccess => _cache.resolveAgendaAccess(
    service: _controller.agenda,
    failure: _controller.localAgendaFailure,
    term: _controller.currentAgendaTerm,
    onChanged: _controller.notifyAgendaChanged,
    prepareSync: _controller.prepareAgendaSync,
    ensureSchedule: _controller.canSaveScheduleSemester
        ? _controller.ensureAgendaSchedule
        : null,
    saver: _inputs().agendaFileSaver,
  );

  ExamDetailAccess get examAccess =>
      _cache.resolveExamAccess(_controller.loadAcademicTerms);

  ScheduleDetailAccess get scheduleAccess => _cache.resolveScheduleAccess(
    imports: _controller.scheduleImports,
    canSave: _controller.canSaveScheduleSemester,
    loadTerms: _controller.loadAcademicTerms,
    loadWeeks: _controller.loadAcademicWeeks,
    onSave: _controller.saveScheduleSemester,
    onCancelImport: _controller.cancelScheduleImport,
  );

  GradesDetailAccess get gradesAccess {
    final watch = _gradeWatch();
    return _cache.resolveGradesAccess(
      loadAllGrades: _controller.loadAllGrades,
      scoreNotice: watch.notice,
      checkRoute: watch.checkedRoute,
      consumeNotice: watch.consumeNotice,
    );
  }

  LibbookDetailAccess get libbookAccess => _cache.resolveLibbookAccess(
    prepareReserve: _controller.prepareLibbookReserveWrite,
    prepareCancel: _controller.prepareLibbookCancelWrite,
  );

  EvaluationDetailAccess get evaluationAccess => _cache.resolveEvaluationAccess(
    canPrepare: _controller.hasEvaluationSubmissionBackendCapabilities,
    prepareWrite: _controller.prepareEvaluationWrite,
  );

  ShellWriteInputs get shellWrite => ShellWriteInputs(
    writeState: _controller.writeCoordinator.state,
    onRunWritePrepare: _controller.writeCoordinator.prepareForUi,
    onCancelWrite: _controller.writeCoordinator.cancelForUi,
    onConfirmWrite: _controller.writeCoordinator.confirmForUi,
    onDiscardWriteIntent: _controller.discardWriteIntent,
    onCommitWrite: commitWrite,
    writeReadbacks: _controller.writeReadbacks,
    writeReadbackError: _controller.writeReadbackError,
    onDismissWriteReadback: _controller.canClearBusinessCache
        ? _controller.dismissWriteReadback
        : null,
    onRefreshWriteReadbacks: _controller.refreshWriteReadbacks,
  );

  ShellFileInputs get shellFiles {
    final currentInputs = _inputs();
    return ShellFileInputs(
      bhpanService: _controller.bhpanService,
      onPickBhpanFile: currentInputs.bhpanFilePicker.pick,
      onPickBhpanDownload: currentInputs.bhpanFileSaver.select,
      onPreviewBhpanFile: currentInputs.bhpanFilePreviewer.isAvailable
          ? currentInputs.bhpanFilePreviewer.select
          : null,
      onBhpanDeliveryFailure: _controller.recordBhpanDeliveryFailure,
      cloudPrintService: cloudPrintAccess,
    );
  }

  ShellCampusInputs get shellCampus => ShellCampusInputs(
    campusAccountService: _controller.campusAccountService,
    ihomeService: _controller.ihomeService,
    healthCloudRead: _controller.healthCloudRead,
    financeService: _controller.financeService,
  );

  ShellLibraryInputs get shellLoans => ShellLibraryInputs(
    readLibraryLoans: _controller.canReadLibraryLoans
        ? _controller.readLibraryLoans
        : null,
    pendingLibraryLoans: _controller.writeCoordinator.pendingLibraryLoanIds,
    onRecheckLibraryLoan: _controller.writeCoordinator.recheckLibraryLoan,
    onPrepareLibraryLoanRenewWrite: _controller.canPrepareLibraryLoanRenew
        ? _controller.prepareLibraryLoanRenew
        : null,
    libbookAccess: libbookAccess,
  );

  ShellReadInputs get shellReads => ShellReadInputs(
    snapshots: _controller.snapshots,
    onRefresh: _controller.refreshSchoolAgenda,
    onRetryFeature: _controller.retryFeature,
    onFeatureQuery: _cache.resolveFeatureQuery(
      (feature, query) => _controller.refreshFeatureQuery(feature, query),
    ),
    agendaEpoch: _controller.agendaProjectionEpoch,
    agendaSchoolRoute: _controller.currentAgendaRoute,
  );

  ShellDetailInputs shellDetails(LocalDataOwnerScope owner) =>
      ShellDetailInputs(
        agenda: agendaAccess,
        examAccess: examAccess,
        scheduleAccess: scheduleAccess,
        gradesAccess: gradesAccess,
        ygdkAccess: ygdkAccess(owner),
        cgyyAccess: cgyyAccess(owner),
        signinAccess: signinAccess(owner),
        evaluationAccess: evaluationAccess,
        assignmentAccess: assignmentAccess,
        onPrepareBykcWrite: _cache.resolvePrepareBykcWrite(
          (operation, courseId) =>
              _controller.prepareBykcWrite(operation, courseId),
        ),
        onPrepareBykcSignWrite: _cache.resolvePrepareBykcSignWrite(
          (action) => _controller.prepareBykcSignAction(
            action,
            locate: () => locationProvider.currentLocation(),
          ),
        ),
      );
}
