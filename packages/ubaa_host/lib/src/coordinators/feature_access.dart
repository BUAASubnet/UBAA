import 'dart:async';

import 'package:flutter/widgets.dart'
    show BuildContext, GlobalKey, ObjectKey, ValueNotifier, Widget;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../host_config.dart';
import '../local_data.dart';
import '../session_bindings.dart';
import '../spoc_files.dart';
import 'agenda_access_coordinator.dart';
import 'grade_score_watch.dart';
import 'grades_access_coordinator.dart';
import 'host_stores.dart';
import 'schedule_imports.dart';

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

/// 宿主与主界面各功能模块的 Access、直接写入与本地数据接线器。
final class HostFeatureAccess {
  HostFeatureAccess({
    required AppSession session,
    required HostSessionBindings bindings,
    required this.onTaskLogin,
    required HostFeatureInputs Function() inputs,
    required HostLocalData Function() localData,
    required HostStores Function() stores,
    HostGradeScoreWatch? Function()? gradeWatch,
  }) : _session = session,
       _bindings = bindings,
       _auth = session.current,
       _inputs = inputs,
       _localData = localData,
       _stores = stores,
       _grades = HostGradesAccess(session.current, gradeWatch: gradeWatch);

  final AppSession _session;
  final HostSessionBindings _bindings;
  final void Function(BuildContext, AiTaskAuthentication) onTaskLogin;
  final AuthenticatedSession _auth;
  final HostFeatureInputs Function() _inputs;
  final HostLocalData Function() _localData;
  final HostStores Function() _stores;
  final HostGradesAccess _grades;
  late final HostAgendaAccess _agenda = HostAgendaAccess(
    _auth,
    _bindings,
    () => _inputs().agendaFileSaver,
  );

  late final FinanceService _financeService = _SessionFinanceService(_auth);
  final widgetReminder =
      ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
        owner: null,
        settings: const YgdkReminderSettings(enabled: false),
      ));
  late final scheduleImports = HostScheduleImports(_auth);
  void dispose() {
    _agenda.dispose();
    widgetReminder.dispose();
    scheduleImports.dispose();
  }

  PermissionedPhotoPicker? get photoPicker {
    final media = _inputs().media;
    final picker = media.photoPicker;
    final permissions = media.permissionGateway;
    if (picker == null || !picker.isAvailable || permissions == null) {
      return null;
    }
    return PermissionedPhotoPicker(permissions: permissions, picker: picker);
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

  late final signinAccess = _signinAccess();
  SigninDetailAccess _signinAccess() {
    final media = _inputs().media;
    final canSave = media.galleryImageSaver.isAvailable;
    final saver = media.galleryImageSaver;
    return SigninDetailAccess(
      fetchQr: (courseId, offset) => _auth.guard(
        () => _auth.fetchSigninQr(courseId, offset),
        operation: DiagnosticOperation.signinQr,
        background: true,
      ),
      checkStatus: (courseId) => _auth.guard(
        () => _auth.checkSigninSigned(courseId),
        operation: DiagnosticOperation.readback,
        background: true,
      ),
      scan: (target, confirmMismatch) => _auth.guard(() async {
        final handle = await _session.prepareSigninScan();
        try {
          _auth.checkCurrent();
          final qrRaw = await scanSigninQr();
          if (qrRaw == null) return null;
          _auth.checkCurrent();
          final parsed = _auth.parseSigninScanQr(qrRaw);
          if (parsed.courseId != target && !await confirmMismatch()) {
            return null;
          }
          _auth.checkCurrent();
          return await _auth.commitScan(handle, qrRaw);
        } finally {
          handle.cancel();
        }
      }, operation: DiagnosticOperation.signinScan),
      saveQr: canSave
          ? (png, name) => _auth.guard(() async {
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            }, operation: DiagnosticOperation.signinSave)
          : null,
    );
  }

  /// 助手只允许本轮选中的课程，不在二维码不符时替换用户的目标。
  Future<ActionResult?> scanBusiness(
    String target,
    Future<bool> Function() recheck,
  ) => _auth.guard(() async {
    final handle = await _session.prepareSigninScan();
    try {
      _auth.checkCurrent();
      final qr = await scanSigninQr();
      if (qr == null) return null;
      _auth.checkCurrent();
      if (_auth.parseSigninScanQr(qr).courseId != target || !await recheck())
        return null;
      _auth.checkCurrent();
      return await _auth.commitScan(handle, qr);
    } finally {
      handle.cancel();
    }
  }, operation: DiagnosticOperation.signinScan);

  String? get connectionStatus {
    if (_auth.offline.value) return '网络已断开，当前页面会保留';
    if (_session.needsInteraction.value != null) return '需要重新登录，当前页面会保留';
    return null;
  }

  late final ygdkAccess = _ygdkAccess();
  YgdkDetailAccess _ygdkAccess() {
    final picker = photoPicker;
    final canSubmit = picker != null;
    final preferences = _auth.accountKey.isEmpty
        ? null
        : YgdkReminderPreferences(
            _auth,
            _stores().reminder,
            () => _localData().preferenceMigration,
          );
    return YgdkDetailAccess(
      loadReminder: preferences?.read,
      saveReminder: preferences?.save,
      publishReminder: (settings) {
        final effective =
            settings ?? const YgdkReminderSettings(enabled: false);
        _auth.store.setYgdkReminderSettings(effective);
        widgetReminder.value = (owner: _auth.account.id, settings: effective);
        unawaited(_auth.store.recomputeHomeTodosLocal());
      },
      submit: canSubmit
          ? (input) => _auth.guard(() => _auth.ygdkSubmit(input))
          : null,
      pickPhoto: canSubmit ? picker.pickPhoto : null,
      capturePhoto: canSubmit && picker.canCapturePhoto
          ? picker.capturePhoto
          : null,
    );
  }

  late final cgyyAccess = _cgyyAccess();
  CgyyDetailAccess _cgyyAccess() {
    final preferences = _auth.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            _auth,
            _stores().cgyyDefaults,
            () => _localData().preferenceMigration,
          );
    return CgyyDetailAccess(
      openLockDisplay: ({required userInitiated}) => _auth.guard(
        _auth.openCgyyLockDisplay,
        operation: DiagnosticOperation.cgyyLock,
        background: !userInitiated,
      ),
      readLockDisplay: (session, {required userInitiated}) => _auth.guard(
        session.read,
        operation: DiagnosticOperation.cgyyLock,
        background: !userInitiated,
      ),
      loadPurposes: (forceRefresh) => _auth.guard(
        () => _auth.fetchCgyyPurposes(forceRefresh: forceRefresh),
        operation: DiagnosticOperation.cgyyPurposes,
      ),
      hangzhou: HangzhouCgyyShellCallbacks(
        loadCaptcha: () => _auth.guard(
          _auth.hangzhouCgyyCaptcha,
          operation: DiagnosticOperation.cgyyCaptcha,
        ),
        submit: (input) =>
            _auth.guard(() => _auth.hangzhouCgyySubmitReservation(input)),
        cancel: (action, reason) => _auth.guard(
          () => _auth.hangzhouCgyyCancelOrder(action, reason: reason),
        ),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      cancel: (action) => _auth.guard(() => _auth.cgyyCancelOrder(action)),
      submit: (input) => _auth.guard(() => _auth.cgyySubmitReservation(input)),
    );
  }

  late final appInfo = _inputs().appInformation ?? SystemAppInformation();

  Widget withAssistant(
    Widget shell,
    GlobalKey<WidgetNavigationState> shellKey,
  ) {
    final assistant = _session.assistant;
    if (!_session.canManageAssistant) return shell;
    final study = _stores().study;
    return AssistantControls(
      enabled: assistant != null,
      recipient: () {
        _auth.checkCurrent();
        return _session.assistantRecipient();
      },
      setEnabled: (enabled) async {
        _auth.checkCurrent();
        await Future.wait([
          _session.setAssistantEnabled(enabled),
          if (!enabled && study != null) study.signOut(),
        ]);
      },
      clearLocalData: () {
        _auth.checkCurrent();
        return _session.clearAssistantLocalData();
      },
      child: assistant == null
          ? shell
          : AssistantEntry(
              onTaskLogin: onTaskLogin,
              reminders: study == null || _auth.accountKey.isEmpty
                  ? null
                  : study.bind(
                      _auth.accountKey,
                      () =>
                          _auth.isActive &&
                          identical(_session.assistant, assistant),
                    ),
              key: ObjectKey(_session.assistantLifetime),
              service: assistant,
              courseHub: () => _bindings.courseHub.value,
              links: () => _auth.isActive
                  ? shellKey.currentState?.assistantLinks() ?? const []
                  : const [],
              device: () => _auth.isActive
                  ? shellKey.currentState?.assistantDevice()
                  : null,
              files: assistantFiles(assistant),
              scan: scanBusiness,
              cgyy: cgyyAccess,
              sport: ygdkAccess,
              child: shell,
            ),
    );
  }

  AiFileAccess assistantFiles(AiService assistant) => AiFileAccess(
    isCurrent: () => _auth.isActive && identical(_session.assistant, assistant),
    assignments: assignmentAccess,
    files: shellFiles,
    write: shellWrite.onBhpanWrite,
    readAssignments: _auth.readAssignments,
  );

  late final assignmentAccess = _assignmentAccess();
  AssignmentDetailAccess _assignmentAccess() {
    final currentInputs = _inputs();
    final saver = CourseFileSaver(
      currentInputs.bhpanFileSaver,
      () => _auth.isActive,
    );
    final spocFiles = _auth.spocFiles;
    final classroom = _auth.classroom;
    final delivery = spocFiles == null
        ? null
        : SpocFilesDelivery(service: spocFiles, saver: saver);
    final filesAccess = spocFiles == null
        ? null
        : SpocFilesAccess(
            service: spocFiles,
            downloadFile: (file, current) => _auth.guard(
              () => delivery!.downloadAssignment(file, current),
              operation: DiagnosticOperation.spocDownload,
            ),
            downloadCourseFile: (file, current) => _auth.guard(
              () => delivery!.downloadCourse(file, current),
              operation: DiagnosticOperation.spocDownload,
            ),
          );
    final classroomAccess = classroom == null || spocFiles == null
        ? null
        : SpocClassroomAccess(
            service: classroom,
            localOcr: classroomLocalOcr,
            studyBinding: _auth.assistantListenable,
            courses: spocFiles.courses,
            openExternal: (uri) async {
              final opener = currentInputs.urlOpener;
              if (opener != null) {
                await opener(uri);
              } else {
                await currentInputs.openExternalUrl(uri);
              }
            },
            playback: currentInputs.media.videoPlayback,
            exportSlides: (slides, {onProgress}) => prepareClassroomSlideExport(
              slides: slides,
              saver: saver,
              onProgress: onProgress,
            ),
          );
    return AssignmentDetailAccess(
      files: filesAccess,
      classroom: classroomAccess,
      submit: (action, path, name) => _auth.guard(
        () =>
            _auth.spocSubmitAssignment(action: action, path: path, name: name),
      ),
      pickFile: () => pickSpocSubmitFile(currentInputs.bhpanFilePicker),
    );
  }

  late final examAccess = ExamDetailAccess(
    loadTerms: (force) => _auth.loadTerms(CoreSlotId.examTerms, force),
  );
  ScheduleDetailAccess get scheduleAccess => ScheduleDetailAccess(
    imports: Map.unmodifiable(scheduleImports.state.value),
    loadTerms: (force) => _auth.loadTerms(CoreSlotId.scheduleTerms, force),
    loadWeeks: _auth.loadScheduleWeeks,
    onSave: scheduleImports.save,
    onCancelImport: scheduleImports.cancel,
  );

  late final cloudPrintAccess = _cloudPrint();
  CloudPrintAccess? _cloudPrint() {
    final service = _auth.cloudPrint;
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

  UiError _recordBhpanDeliveryFailure(
    BhpanService service,
    Object error,
    StackTrace stack,
  ) => identical(service, _auth.bhpan)
      ? _auth.diagnostics.capture(
          DiagnosticOperation.bhpanDelivery,
          error,
          stack,
        )
      : UbaaErrorMapper.fromObject(error);

  Future<HealthCloudPage> _readHealthCloud(String? year) =>
      _auth.fetchHealthCloudPage(year: year);

  GradesDetailAccess get gradesAccess => _grades.access;

  late final libbookAccess = LibbookDetailAccess(
    reserve: (action) => _auth.guard(() => _auth.libbookReserve(action)),
    cancel: (action) => _auth.guard(() => _auth.libbookCancelBooking(action)),
  );

  late final evaluationAccess = EvaluationDetailAccess(
    submit: (targets) => _auth.guard(() => _auth.submitEvaluations(targets)),
  );

  ShellWriteInputs get shellWrite => ShellWriteInputs(
    enabled: true,
    onBhpanWrite: (mutation) => _auth.guard(() => _auth.bhpanWrite(mutation)),
    onWriteCompleted: (operation) async {
      // 评教由 Core 核对事件统一刷新，覆盖部分成功和结果未知。
      if (operation == WriteOperation.evaluationSubmitCourses) return;
      if (operation.feature case final feature?) {
        await _bindings.onRetryFeature(feature);
        if (!_auth.isActive) {
          return;
        }
        if (_bindings.snapshotListenables[feature]?.value.error
            case final error?) {
          throw error;
        }
      }
    },
  );

  ShellFileInputs get shellFiles {
    final currentInputs = _inputs();
    return ShellFileInputs(
      bhpanService: _auth.bhpan,
      onPickBhpanFile: currentInputs.bhpanFilePicker.pick,
      onPickBhpanDownload: currentInputs.bhpanFileSaver.select,
      onPreviewBhpanFile: currentInputs.bhpanFilePreviewer.isAvailable
          ? currentInputs.bhpanFilePreviewer.select
          : null,
      onBhpanDeliveryFailure: _recordBhpanDeliveryFailure,
      cloudPrintService: cloudPrintAccess,
    );
  }

  ShellCampusInputs get shellCampus => ShellCampusInputs(
    campusAccountService: _bindings.campusAccountService,
    campusOverview: _bindings.campusOverview,
    onVisibilityChanged: _bindings.onCampusVisibilityChanged,
    ihomeService: _auth.ihome,
    healthCloudRead: _readHealthCloud,
    financeService: _financeService,
  );

  ShellLibraryInputs get shellLoans => ShellLibraryInputs(
    readLibraryLoans: _bindings.readLibraryLoans,
    onVisibilityChanged: _bindings.onLoansVisibilityChanged,
    onLibraryLoanRenew: (request) =>
        _auth.guard(() => _auth.libraryLoanRenew(request)),
    libbookAccess: libbookAccess,
  );

  Future<void> refreshHome() async {
    if (_agenda.reopenIfFailed() case final reopening?) await reopening;
    await _bindings.refreshHome();
  }

  ShellReadInputs get shellReads => ShellReadInputs(
    snapshots: _bindings.initialSnapshots,
    featureMutations: _auth.featureMutations,
    snapshotListenables: _bindings.snapshotListenables,
    agendaEpoch: _agenda.agendaEpoch,
    onRefresh: refreshHome,
    onRetryFeature: _bindings.onRetryFeature,
    onFeatureQuery: _bindings.onFeatureQuery,
    onFeatureEnter: _bindings.onEnterFeature,
    onFeatureExit: _bindings.onExitFeature,
  );

  ShellDetailInputs get shellDetails => ShellDetailInputs(
    agenda: _agenda.access,
    examAccess: examAccess,
    scheduleAccess: scheduleAccess,
    gradesAccess: gradesAccess,
    ygdkAccess: ygdkAccess,
    cgyyAccess: cgyyAccess,
    signinAccess: signinAccess,
    evaluationAccess: evaluationAccess,
    assignmentAccess: assignmentAccess,
    onBykcCourseAction: (operation, courseId) =>
        _afterBykc(() => _auth.changeBykcCourse(operation, courseId)),
    onBykcSign: (action) => _afterBykc(() => _auth.bykcSignCourse(action)),
  );

  Future<ActionResult> _afterBykc(Future<ActionResult> Function() write) async {
    final result = await _auth.guard(write);
    if (result.success && _auth.isActive)
      _bindings.markBykcDynamicInvalidated();
    return result;
  }
}

final class _SessionFinanceService implements FinanceService {
  const _SessionFinanceService(this._session);
  final AuthenticatedSession _session;

  @override
  Future<FinanceSnapshot?> cached() => _session.readCachedFinance();

  @override
  Future<FinanceSnapshot> refresh() => _session.fetchFinanceIncomes();
}
