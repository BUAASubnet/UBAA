import 'dart:async';

import 'package:flutter/widgets.dart'
    show BuildContext, GlobalKey, ObjectKey, ValueNotifier, Widget;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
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
    required HostCallbackCache cache,
    required HostFeatureInputs Function() inputs,
    required HostLocalData Function() localData,
    required HostStores Function() stores,
    required Future<void> Function(LocalDataOwnerScope, String, String)
    savePlace,
    HostGradeScoreWatch? Function()? gradeWatch,
  }) : _session = session,
       _bindings = bindings,
       _cache = cache,
       _inputs = inputs,
       _localData = localData,
       _stores = stores,
       _savePlace = savePlace,
       _grades = HostGradesAccess(session, cache, gradeWatch: gradeWatch);

  final AppSession _session;
  final HostSessionBindings _bindings;
  final void Function(BuildContext, AiTaskAuthentication) onTaskLogin;
  final HostCallbackCache _cache;
  final HostFeatureInputs Function() _inputs;
  final HostLocalData Function() _localData;
  final HostStores Function() _stores;
  final Future<void> Function(LocalDataOwnerScope, String, String) _savePlace;
  final HostGradesAccess _grades;
  late final HostAgendaAccess _agenda = HostAgendaAccess(
    _session,
    _bindings,
    _cache,
    () => _inputs().agendaFileSaver,
  );

  late final FinanceService _financeService = _SessionFinanceService(_session);
  final widgetReminder =
      ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
        owner: null,
        settings: const YgdkReminderSettings(enabled: false),
      ));
  late final scheduleImports = HostScheduleImports(_session);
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

  Future<T> _guard<T>(
    Future<T> Function() run, {
    DiagnosticOperation operation = DiagnosticOperation.writeCommit,
    bool background = false,
  }) async {
    final generation = _session.accountGeneration;
    final watch = Stopwatch()..start();
    try {
      return await run();
    } on Object catch (error, stack) {
      if (_session.isDisposed || generation != _session.accountGeneration) {
        throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
      }
      final issue = _session.diagnostics.capture(
        operation,
        error,
        stack,
        elapsed: watch.elapsed,
        background: background,
      );
      _session.reportSchoolError(issue);
      Error.throwWithStackTrace(issue, stack);
    }
  }

  SigninDetailAccess signinAccess(LocalDataOwnerScope owner) {
    final media = _inputs().media;
    final canSave = media.galleryImageSaver.isAvailable;
    final qrScanner = media.qrScanner;
    final saver = media.galleryImageSaver;
    final key = (owner, canSave, qrScanner, saver);
    final cached = _cache.signin;
    if (cached != null && cached.key == key) return cached.value;
    final value = SigninDetailAccess(
      fetchQr: (courseId, offset) => _guard(
        () => _session.fetchSigninQr(courseId, offset),
        operation: DiagnosticOperation.signinQr,
        background: true,
      ),
      checkStatus: (courseId) => _guard(
        () => _session.checkSigninSigned(courseId),
        operation: DiagnosticOperation.readback,
        background: true,
      ),
      scan: (target, confirmMismatch) => _guard(() async {
        owner.checkCurrent();
        final handle = await _session.prepareSigninScan();
        try {
          final qrRaw = await scanSigninQr();
          if (qrRaw == null) return null;
          final parsed = _session.parseSigninScanQr(qrRaw);
          if (parsed.courseId != target && !await confirmMismatch()) {
            return null;
          }
          owner.checkCurrent();
          return await _commitScan(handle, qrRaw, owner);
        } finally {
          handle.cancel();
        }
      }, operation: DiagnosticOperation.signinScan),
      saveQr: canSave
          ? (png, name) => _guard(() async {
              owner.checkCurrent();
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            }, operation: DiagnosticOperation.signinSave)
          : null,
    );
    _cache.signin = (key: key, value: value);
    return value;
  }

  /// 助手只允许本轮选中的课程，不在二维码不符时替换用户的目标。
  Future<ActionResult?> scanBusiness(
    String target,
    Future<bool> Function() recheck,
  ) => _guard(() async {
    final owner = currentOwnerScope();
    owner.checkCurrent();
    final handle = await _session.prepareSigninScan();
    try {
      owner.checkCurrent();
      final qr = await scanSigninQr();
      if (qr == null) return null;
      owner.checkCurrent();
      if (_session.parseSigninScanQr(qr).courseId != target || !await recheck())
        return null;
      owner.checkCurrent();
      return await _commitScan(handle, qr, owner);
    } finally {
      handle.cancel();
    }
  }, operation: DiagnosticOperation.signinScan);

  Future<ActionResult> _commitScan(
    SigninScanHandle handle,
    String qr,
    LocalDataOwnerScope owner,
  ) async {
    const write = WriteOperation.signinCommitScan;
    final ActionResult result;
    try {
      result = await _session.diagnostics.observeWrite(
        write,
        () => handle.commit(qr),
        isCurrent: owner.isCurrent,
      );
    } on Object catch (error) {
      if (!owner.isCurrent()) rethrow;
      final issue = UbaaErrorMapper.fromObject(error);
      if (issue.action != UiErrorAction.verify) rethrow;
      await _readScanStatus(owner, issue);
      throw issue;
    }
    if (!result.success) {
      final issue = result.issue!;
      if (issue.code != UbaaErrorCode.businessRejected) return result;
      return result.withIssue(
        issue.withPresentation(
          title: '扫码签到未完成',
          message: '学校未确认签到成功，请先刷新每日课程，核对签到状态。',
        ),
      );
    }
    final issue = await _readScanStatus(owner, null);
    return issue == null ? result : result.withIssue(issue);
  }

  Future<UiError?> _readScanStatus(
    LocalDataOwnerScope owner,
    UiError? original,
  ) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.signinToday,
      userInitiated: false,
    );
    owner.checkCurrent();
    final state = _session.store.signinToday.value;
    final issue = state.issue ?? state.data?.error;
    if (issue != null) {
      _session.diagnostics.markReadback(
        WriteOperation.signinCommitScan,
        issue,
        original,
      );
    }
    return issue;
  }

  String? get connectionStatus {
    if (_session.offline.value) return '网络已断开，当前页面会保留';
    if (_session.needsInteraction.value != null) return '需要重新登录，当前页面会保留';
    return null;
  }

  YgdkDetailAccess ygdkAccess(LocalDataOwnerScope owner) {
    final picker = photoPicker;
    final canSubmit = picker != null;
    final media = _inputs().media;
    final key = (owner, canSubmit, media.photoPicker, media.permissionGateway);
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
      loadReminder: preferences?.read,
      saveReminder: preferences?.save,
      publishReminder: (settings) {
        final effective =
            settings ?? const YgdkReminderSettings(enabled: false);
        _session.store.setYgdkReminderSettings(effective);
        widgetReminder.value = (
          owner: _session.localAccountId,
          settings: effective,
        );
        unawaited(_session.store.recomputeHomeTodosLocal());
      },
      submit: canSubmit
          ? (input) => _guard(() => _session.ygdkSubmit(input))
          : null,
      pickPhoto: canSubmit ? picker.pickPhoto : null,
      capturePhoto: canSubmit && picker.canCapturePhoto
          ? picker.capturePhoto
          : null,
    );
    _cache.ygdk = (key: key, value: value);
    return value;
  }

  CgyyDetailAccess cgyyAccess(LocalDataOwnerScope owner) {
    final cached = _cache.cgyy;
    if (cached != null && identical(cached.owner, owner)) return cached.value;
    final preferences = owner.accountKey.isEmpty
        ? null
        : CgyyDefaultPreferences(
            owner,
            _stores().cgyyDefaults,
            () => _localData().preferenceMigration,
          );
    final value = CgyyDetailAccess(
      openLockDisplay: ({required userInitiated}) => _guard(
        _session.openCgyyLockDisplay,
        operation: DiagnosticOperation.cgyyLock,
        background: !userInitiated,
      ),
      readLockDisplay: (session, {required userInitiated}) => _guard(
        session.read,
        operation: DiagnosticOperation.cgyyLock,
        background: !userInitiated,
      ),
      loadPurposes: (forceRefresh) => _guard(
        () => _session.fetchCgyyPurposes(forceRefresh: forceRefresh),
        operation: DiagnosticOperation.cgyyPurposes,
      ),
      hangzhou: HangzhouCgyyShellCallbacks(
        loadCaptcha: () => _guard(
          _session.hangzhouCgyyCaptcha,
          operation: DiagnosticOperation.cgyyCaptcha,
        ),
        submit: (input) =>
            _guard(() => _session.hangzhouCgyySubmitReservation(input)),
        cancel: (action, reason) => _guard(
          () => _session.hangzhouCgyyCancelOrder(action, reason: reason),
        ),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      cancel: (action) => _guard(() => _session.cgyyCancelOrder(action)),
      submit: (input) => _guard(() => _session.cgyySubmitReservation(input)),
    );
    _cache.cgyy = (owner: owner, value: value);
    return value;
  }

  LocalDataOwnerScope currentOwnerScope() {
    final generation = _session.accountGeneration;
    final accountKey =
        _session.user.value?.accountScope ??
        _session.user.value?.username ??
        '';
    return LocalDataOwnerScope(
      accountKey: accountKey,
      isCurrent: () =>
          !_session.isDisposed && _session.accountGeneration == generation,
    );
  }

  OwnerBundle ownerBundle() {
    final current = currentOwnerScope();
    final user = _session.user.value;
    final key = (
      current.accountKey,
      user?.accountScope,
      user?.schoolId,
      user?.username,
      _session.accountGeneration,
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
    final aliases = <String>[
      if (user?.schoolId case final id? when id.isNotEmpty) id,
      if (user != null && user.username.isNotEmpty) user.username,
    ];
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
      onLogoutAndClearAccount: () =>
          localData.logoutAndClearLocalData(current, aliases: aliases),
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

  Widget withAssistant(
    Widget shell,
    LocalDataOwnerScope localOwner,
    GlobalKey<WidgetNavigationState> shellKey,
  ) {
    final assistant = _session.assistant;
    if (!_session.canManageAssistant) return shell;
    final study = _stores().study;
    return AssistantControls(
      enabled: assistant != null,
      recipient: () {
        localOwner.checkCurrent();
        return _session.assistantRecipient();
      },
      setEnabled: (enabled) async {
        localOwner.checkCurrent();
        await Future.wait([
          _session.setAssistantEnabled(enabled),
          if (!enabled && study != null) study.signOut(),
        ]);
      },
      clearLocalData: () {
        localOwner.checkCurrent();
        return _session.clearAssistantLocalData();
      },
      child: assistant == null
          ? shell
          : AssistantEntry(
              onTaskLogin: onTaskLogin,
              reminders: study == null || localOwner.accountKey.isEmpty
                  ? null
                  : study.bind(
                      localOwner.accountKey,
                      () =>
                          localOwner.isCurrent() &&
                          identical(_session.assistant, assistant),
                    ),
              key: ObjectKey(_session.assistantLifetime),
              service: assistant,
              courseHub: () => _bindings.courseHub.value,
              links: () => shellKey.currentState?.assistantLinks() ?? const [],
              device: () => shellKey.currentState?.assistantDevice(),
              files: assistantFiles(assistant),
              scan: scanBusiness,
              cgyy: cgyyAccess(localOwner),
              sport: ygdkAccess(localOwner),
              child: shell,
            ),
    );
  }

  AiFileAccess? assistantFiles(AiService assistant) {
    final client = _session.activeClient;
    if (client == null) return null;
    final owner = currentOwnerScope();
    return AiFileAccess(
      isCurrent: () =>
          owner.isCurrent() &&
          identical(_session.activeClient, client) &&
          identical(_session.assistant, assistant),
      assignments: assignmentAccess,
      files: shellFiles,
      write: shellWrite.onBhpanWrite,
      readAssignments: (id) => _guard(() async {
        final data = id == null
            ? await client.fetchCoreSlot(
                CoreSlotId.spocAssignments,
                forceRefresh: true,
              )
            : await client.fetchDynamicSlot(
                SpocDetailKey(id),
                forceRefresh: true,
              );
        if (data is FeatureResult) return data;
        throw const UiError(
          code: UbaaErrorCode.upstreamUnavailable,
          title: '读取作业失败',
          message: '未取得最新作业，请联网核对。',
        );
      }, operation: DiagnosticOperation.spocFiles),
    );
  }

  AssignmentDetailAccess get assignmentAccess {
    final client = _session.activeClient;
    final currentInputs = _inputs();
    final key = (
      client,
      _session.accountGeneration,
      currentInputs.bhpanFilePicker,
      currentInputs.bhpanFileSaver,
      currentInputs.media.videoPlayback,
      currentInputs.urlOpener,
    );
    return _cache.resolveAssignmentAccess(
      key: key,
      create: () {
        final owner = currentOwnerScope();
        final saver = CourseFileSaver(
          currentInputs.bhpanFileSaver,
          () => owner.isCurrent() && identical(client, _session.activeClient),
        );
        final spocFiles = _session.spocFiles;
        final classroom = _session.classroom;
        final delivery = spocFiles == null
            ? null
            : SpocFilesDelivery(service: spocFiles, saver: saver);
        final filesAccess = spocFiles == null
            ? null
            : SpocFilesAccess(
                service: spocFiles,
                downloadFile: (file, current) => _guard(
                  () => delivery!.downloadAssignment(file, current),
                  operation: DiagnosticOperation.spocDownload,
                ),
                downloadCourseFile: (file, current) => _guard(
                  () => delivery!.downloadCourse(file, current),
                  operation: DiagnosticOperation.spocDownload,
                ),
              );
        final classroomAccess = classroom == null || spocFiles == null
            ? null
            : SpocClassroomAccess(
                service: classroom,
                localOcr: classroomLocalOcr,
                studyBinding: _session.classroomStudy,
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
                exportSlides: (slides, {onProgress}) =>
                    prepareClassroomSlideExport(
                      slides: slides,
                      saver: saver,
                      onProgress: onProgress,
                    ),
              );
        return AssignmentDetailAccess(
          files: filesAccess,
          classroom: classroomAccess,
          submit: (action, path, name) => _guard(
            () => _session.spocSubmitAssignment(
              action: action,
              path: path,
              name: name,
            ),
          ),
          pickFile: () => pickSpocSubmitFile(currentInputs.bhpanFilePicker),
        );
      },
    );
  }

  Future<FeatureResult> _loadScheduleTerms({
    FeatureId feature = FeatureId.schedule,
    bool forceRefresh = false,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.scheduleTerms.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const FeatureResult.empty();
  }

  Future<FeatureResult> _loadScheduleWeeks(
    String termCode, {
    bool forceRefresh = false,
  }) async {
    final trimmed = termCode.trim();
    if (trimmed.isNotEmpty) {
      final key = ScheduleWeeksKey(trimmed);
      await _session.store.refreshDynamicSlot<FeatureResult>(
        key,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
      );
      final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
      if (slot.issue != null) throw slot.issue!;
      return slot.data ?? const FeatureResult.empty();
    }
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleWeeks,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.scheduleWeeks.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const FeatureResult.empty();
  }

  Future<FeatureResult> _loadExamTerms({
    FeatureId feature = FeatureId.exam,
    bool forceRefresh = false,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.examTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.examTerms.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const FeatureResult.empty();
  }

  ExamDetailAccess get examAccess => _cache.resolveExamAccess(_loadExamTerms);

  ScheduleDetailAccess get scheduleAccess => _cache.resolveScheduleAccess(
    imports: scheduleImports.state.value,
    canSave: true,
    loadTerms: _loadScheduleTerms,
    loadWeeks: _loadScheduleWeeks,
    onSave: scheduleImports.save,
    onCancelImport: scheduleImports.cancel,
  );

  CloudPrintAccess? get cloudPrintAccess {
    final service = _session.cloudPrint;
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

  UiError _recordBhpanDeliveryFailure(
    BhpanService service,
    Object error,
    StackTrace stack,
  ) => identical(service, _session.bhpan)
      ? _session.diagnostics.capture(
          DiagnosticOperation.bhpanDelivery,
          error,
          stack,
        )
      : UbaaErrorMapper.fromObject(error);

  Future<HealthCloudPage> _readHealthCloud(String? year) =>
      _session.fetchHealthCloudPage(year: year);

  GradesDetailAccess get gradesAccess => _grades.access;

  LibbookDetailAccess get libbookAccess => _cache.resolveLibbookAccess(
    reserve: (action) => _guard(() => _session.libbookReserve(action)),
    cancel: (action) => _guard(() => _session.libbookCancelBooking(action)),
  );

  EvaluationDetailAccess get evaluationAccess => _cache.resolveEvaluationAccess(
    submit: (targets) => _guard(() async {
      final result = await _session.evaluationSubmitCourses(targets);
      if (result.evaluationResult?.stoppedForUpdate == true) {
        _session.reportSchoolError(
          UbaaErrorMapper.fromCode(UbaaErrorCode.updateRequired),
        );
      }
      return result;
    }),
  );

  ShellWriteInputs get shellWrite => ShellWriteInputs(
    enabled: true,
    onBhpanWrite: (mutation) => _guard(() => _session.bhpanWrite(mutation)),
    onWriteCompleted: (operation) async {
      // 评教由 Core 核对事件统一刷新，覆盖部分成功和结果未知。
      if (operation == WriteOperation.evaluationSubmitCourses) return;
      if (operation.feature case final feature?) {
        final generation = _session.accountGeneration;
        await _bindings.onRetryFeature(feature);
        if (_session.isDisposed || generation != _session.accountGeneration) {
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
      bhpanService: _session.bhpan,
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
    ihomeService: _session.ihome,
    healthCloudRead: _readHealthCloud,
    financeService: _financeService,
  );

  ShellLibraryInputs get shellLoans => ShellLibraryInputs(
    readLibraryLoans: _bindings.readLibraryLoans,
    onVisibilityChanged: _bindings.onLoansVisibilityChanged,
    onLibraryLoanRenew: (request) =>
        _guard(() => _session.libraryLoanRenew(request)),
    libbookAccess: libbookAccess,
  );

  Future<void> refreshHome() async {
    if (_agenda.reopenIfFailed() case final reopening?) await reopening;
    await _bindings.refreshHome();
  }

  ShellReadInputs get shellReads => ShellReadInputs(
    snapshots: _bindings.initialSnapshots,
    featureMutations: _session.featureMutations,
    snapshotListenables: _bindings.snapshotListenables,
    agendaEpoch: _agenda.agendaEpoch,
    onRefresh: refreshHome,
    onRetryFeature: _bindings.onRetryFeature,
    onFeatureQuery: _cache.resolveFeatureQuery(_bindings.onFeatureQuery),
    onFeatureEnter: _bindings.onEnterFeature,
    onFeatureExit: _bindings.onExitFeature,
  );

  ShellDetailInputs shellDetails(LocalDataOwnerScope owner) =>
      ShellDetailInputs(
        agenda: _agenda.access(owner),
        examAccess: examAccess,
        scheduleAccess: scheduleAccess,
        gradesAccess: gradesAccess,
        ygdkAccess: ygdkAccess(owner),
        cgyyAccess: cgyyAccess(owner),
        signinAccess: signinAccess(owner),
        evaluationAccess: evaluationAccess,
        assignmentAccess: assignmentAccess,
        onBykcCourseAction: _cache.resolveBykcCourseAction(
          (operation, courseId) => _guard(() async {
            final res = operation == WriteOperation.bykcSelectCourse
                ? await _session.bykcSelectCourse(
                    BykcSelectAction(
                      courseId: courseId,
                      eligibility: ActionEligibility.allowed,
                    ),
                  )
                : await _session.bykcDeselectCourse(
                    BykcDeselectAction(
                      courseId: courseId,
                      eligibility: ActionEligibility.allowed,
                    ),
                  );
            if (res.success) {
              _bindings.markBykcDynamicInvalidated();
            }
            return res;
          }),
        ),
        onBykcSign: _cache.resolveBykcSign(
          owner,
          (action) => _guard(() async {
            owner.checkCurrent();
            if (!action.canSubmit) {
              throw const BackendException(UbaaErrorCode.invalidInput);
            }
            final res = await _session.bykcSignCourse(action);
            owner.checkCurrent();
            if (res.success) {
              _bindings.markBykcDynamicInvalidated();
            }
            return res;
          }),
        ),
      );
}

final class _SessionFinanceService implements FinanceService {
  const _SessionFinanceService(this._session);
  final AppSession _session;

  @override
  Future<FinanceSnapshot?> cached() => _session.readCachedFinance();

  @override
  Future<FinanceSnapshot> refresh() => _session.fetchFinanceIncomes();
}
