import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'package:flutter/widgets.dart'
    show BuildContext, GlobalKey, ObjectKey, ValueNotifier, Widget;
import 'package:ubaa_app/ubaa_app.dart';

import '../../services/assistant_failure.dart'
    show assistantFailurePhase, mapAssistantError;
import '../../ui/features/mail/access.dart' show defaultMailAddressForUser;
import '../host_config.dart';
import '../session_bindings.dart';
import '../session_home_projection.dart' show homeCoreSlots;
import '../spoc_files.dart';
import 'agenda_access_coordinator.dart';
import 'grades_access_coordinator.dart';
import 'notifications.dart';
import 'schedule_imports.dart';
import 'system_calendar.dart';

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

/// 宿主各功能模块的业务动作、写入、媒体与本地数据协调器。
final class HostFeatureAccess {
  HostFeatureAccess({
    required AppSession session,
    required HostSessionBindings bindings,
    required this.onTaskLogin,
    required HostFeatureInputs Function() inputs,
    SystemCalendarGateway? systemCalendarGateway,
    NotificationGateway? notificationGateway,
    PreferenceValues? preferenceValues,
    this.beforeBackgroundSync,
  }) : _session = session,
       _bindings = bindings,
       _auth = session.current,
       _inputs = inputs,
       _systemCalendarGateway = systemCalendarGateway,
       _notificationGateway = notificationGateway,
       _devicePreferences = preferenceValues == null
           ? null
           : DevicePreferences(values: preferenceValues),
       _grades = HostGradesAccess(session.current) {
    // 立即挂载通知与系统日历监听，保持防双响与自动重排同步。
    _notifications;
    if (_systemCalendarGateway != null) {
      _notifications.attachCalendarState(_systemCalendar.stateListenable);
    }
    if (_auth.mail != null) {
      if (_auth.activeMailBindingEpoch != null) {
        _mailBound.value = true;
      } else {
        unawaited(_syncInitialMailBound());
      }
    }
  }

  final AppSession _session;
  final HostSessionBindings _bindings;
  final void Function(BuildContext, AiTaskAuthentication) onTaskLogin;
  final AuthenticatedSession _auth;
  final HostFeatureInputs Function() _inputs;
  final SystemCalendarGateway? _systemCalendarGateway;
  final NotificationGateway? _notificationGateway;
  final DevicePreferences? _devicePreferences;
  final Future<void> Function()? beforeBackgroundSync;
  final HostGradesAccess _grades;
  bool _disposed = false;
  late final HostAgendaAccess _agenda = HostAgendaAccess(
    _auth,
    _bindings,
    () => _inputs().agendaFileSaver,
    systemCalendar: () => _systemCalendar.access,
    reminder: () => widgetReminder.value.settings,
    reminderListenable: widgetReminder,
  );
  late final NotificationCoordinator _notifications = NotificationCoordinator(
    session: _session,
    gateway: _notificationGateway,
    beforeBackgroundSync: beforeBackgroundSync,
    agendaLiveState: _agenda.liveState,
    ygdkReminder: widgetReminder,
    setYgdkReminderEnabled: setYgdkReminderEnabled,
    isDisposed: () => _disposed,
  );
  late final SystemCalendarSyncCoordinator _systemCalendar =
      SystemCalendarSyncCoordinator(
        session: _session,
        gateway: _systemCalendarGateway,
        agendaLiveState: _agenda.liveState,
        reminder: widgetReminder,
        reminderPolicy: _notifications.calendarReminderPolicy,
        preferences: _devicePreferences,
        isDisposed: () => _disposed,
      );

  late final FinanceService finance = _SessionFinanceService(_auth);
  late final widgetReminder =
      ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
        owner: _auth.account.id,
        settings:
            featureAudience(FeatureId.ygdk).matches(_session.accountScope.value)
            ? _auth.accounts.initialReminder()
            : const YgdkReminderSettings(enabled: false),
      ));
  late final scheduleImports = HostScheduleImports(_auth);
  final _mailBound = ValueNotifier<bool>(false);

  void _setMailBound(bool bound) {
    if (!_disposed && _mailBound.value != bound) {
      _mailBound.value = bound;
    }
  }

  Future<void> _syncInitialMailBound() async {
    try {
      final restored = await _auth.restoreMailCredential();
      if (_disposed || !_auth.isActive) return;
      if (restored != null) {
        _setMailBound(restored.bound);
      }
    } on Object {
      // 忽略冷启动邮箱绑定态探测失败，不阻断主页渲染。
    }
  }

  void onAppResumed() {
    unawaited(_systemCalendar.onAppResumed());
    unawaited(_notifications.onAppResumed());
  }

  void dispose() {
    _disposed = true;
    _systemCalendar.dispose();
    _notifications.dispose();
    _agenda.dispose();
    _mailBound.dispose();
    widgetReminder.dispose();
    scheduleImports.dispose();
  }

  NotificationAccess get notificationAccess => _notifications.access;

  Future<void> setYgdkReminderEnabled(bool enabled) async {
    if (_disposed || !_auth.isActive) return;
    final current = widgetReminder.value.owner == _auth.account.id
        ? widgetReminder.value.settings
        : await _auth.accounts.readReminder();
    final next = current.copyWith(enabled: enabled, manualEnabled: enabled);
    await _auth.guard(
      () => _auth.trackWrite(_auth.accounts.saveReminder(next)),
    );
    if (!_disposed && _auth.isActive) {
      publishYgdkReminder(next);
    }
  }

  AgendaAccess get agendaAccess => _agenda.access;
  int get agendaEpoch => _agenda.agendaEpoch;
  BhpanService? get bhpan => _auth.bhpan;
  IhomeService? get ihome => _auth.ihome;
  RepairService? get repair => _auth.repair;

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

  late final SigninCallbacks signin = _buildSignin();
  SigninCallbacks _buildSignin() {
    final media = _inputs().media;
    final saver = media.galleryImageSaver;
    return (
      fetchQr: (courseId, offset) async => (await _auth.guard(
        () => _auth.fetchSigninQr(courseId, offset),
        operation: DiagnosticOperation.signinQr,
        background: true,
      )).data,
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
          if (target != null &&
              parsed.courseId != target &&
              !await confirmMismatch()) {
            return null;
          }
          _auth.checkCurrent();
          return await _auth.commitScan(handle, qrRaw);
        } finally {
          handle.cancel();
        }
      }, operation: DiagnosticOperation.signinScan),
      saveQr: saver.isAvailable
          ? (png, name) => _auth.guard(() async {
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            }, operation: DiagnosticOperation.signinSave)
          : null,
    );
  }

  /// 助手只允许本轮选中的课程，不在二维码不符时替换用户的目标。
  Future<String?> scanBusiness(
    String target,
    Future<bool> Function() recheck,
  ) => _auth.guard(() async {
    _auth.checkCurrent();
    final qr = await scanSigninQr();
    if (qr == null || !await recheck()) return null;
    _auth.checkCurrent();
    return _auth.parseSigninScanQr(qr).courseId == target ? qr : null;
  }, operation: DiagnosticOperation.signinScan);

  String? get connectionStatus {
    if (_auth.offline.value) return '网络已断开，当前页面会保留';
    if (_session.needsInteraction.value case final reason?) return reason;
    return null;
  }

  Future<YgdkReminderSettings> Function()? get ygdkLoadReminder =>
      () => _auth.guard(_auth.accounts.readReminder);
  Future<void> Function(YgdkReminderSettings)? get ygdkSaveReminder =>
      (v) =>
          _auth.guard(() => _auth.trackWrite(_auth.accounts.saveReminder(v)));
  void publishYgdkReminder(YgdkReminderSettings? settings) {
    final effective = settings ?? const YgdkReminderSettings(enabled: false);
    _auth.store.setYgdkReminderSettings(effective);
    final next = (owner: _auth.account.id, settings: effective);
    if (widgetReminder.value != next) {
      widgetReminder.value = next;
    }
    unawaited(_auth.store.recomputeHomeTodosLocal());
  }

  late final YgdkSubmitExecutor? ygdkSubmit = photoPicker != null
      ? (input) => _auth.guard(() => _auth.ygdkSubmit(input))
      : null;
  late final YgdkPhotoPicker? ygdkPickPhoto = photoPicker?.pickPhoto;
  late final YgdkPhotoPicker? ygdkCapturePhoto = switch (photoPicker) {
    final picker? when picker.canCapturePhoto => picker.capturePhoto,
    _ => null,
  };

  Future<CgyyReservationDefaults?> Function()? get cgyyLoadDefaults =>
      () => _auth.guard(_auth.accounts.readCgyy);
  Future<void> Function(CgyyReservationDefaults)? get cgyySaveDefaults =>
      (v) => _auth.guard(() => _auth.trackWrite(_auth.accounts.saveCgyy(v)));

  Future<CgyyLockDisplaySession> cgyyOpenLockDisplay({
    required bool userInitiated,
  }) => _auth.guard(
    _auth.openCgyyLockDisplay,
    operation: DiagnosticOperation.cgyyLock,
    background: !userInitiated,
  );
  Future<CgyyLockDisplay> cgyyReadLockDisplay(
    CgyyLockDisplaySession session, {
    required bool userInitiated,
  }) => _auth.guard(
    session.read,
    operation: DiagnosticOperation.cgyyLock,
    background: !userInitiated,
  );
  Future<ReadResult<CgyyPurposeTypes>> cgyyLoadPurposes(bool forceRefresh) =>
      _auth.guard(
        () => _auth.fetchCgyyPurposes(forceRefresh: forceRefresh),
        operation: DiagnosticOperation.cgyyPurposes,
      );
  late final HangzhouCgyyShellCallbacks cgyyHangzhou =
      HangzhouCgyyShellCallbacks(
        loadCaptcha: () => _auth.guard(
          _auth.hangzhouCgyyCaptcha,
          operation: DiagnosticOperation.cgyyCaptcha,
        ),
        submit: (input) =>
            _auth.guard(() => _auth.hangzhouCgyySubmitReservation(input)),
        cancel: (action, reason) => _auth.guard(
          () => _auth.hangzhouCgyyCancelOrder(action, reason: reason),
        ),
      );
  Future<ActionResult> cgyyCancel(CgyyCancelAction action) =>
      _auth.guard(() => _auth.cgyyCancelOrder(action));
  Future<ActionResult> cgyySubmit(CgyySubmitInput input) =>
      _auth.guard(() => _auth.cgyySubmitReservation(input));

  late final appInfo = _inputs().appInformation ?? SystemAppInformation();

  Widget withAssistant(
    Widget shell,
    GlobalKey<WidgetNavigationState> shellKey,
  ) {
    final assistant = _session.assistant;
    if (!_session.canManageAssistant) return shell;
    return AssistantControls(
      enabled: assistant != null,
      entryHidden: assistant == null && _session.assistantExplicitlyDisabled,
      recipient: () {
        _auth.checkCurrent();
        return _session.assistantRecipient();
      },
      setEnabled: (enabled) async {
        _auth.checkCurrent();
        await _session.setAssistantEnabled(enabled);
      },
      child: assistant == null
          ? shell
          : AssistantEntry(
              pickImage: photoPicker?.assistantPicker,
              pickFile: pickBhpanFile,
              pickDownload: pickBhpanDownload,
              previewFile: previewBhpanFile,
              onTaskLogin: onTaskLogin,
              key: ObjectKey(_session.assistantLifetime),
              service: assistant,
              device: () => _auth.isActive
                  ? shellKey.currentState?.assistantDevice()
                  : null,
              scan: scanBusiness,
              loadCgyyDefaults: cgyyLoadDefaults,
              saveCgyyDefaults: cgyySaveDefaults,
              pickSportPhoto: ygdkPickPhoto,
              captureSportPhoto: ygdkCapturePhoto,
              onOpened: () => _auth.store.telemetry?.opened('assistant'),
              onTurnFinished: ({required elapsed, required empty, error}) {
                if (error != null &&
                    assistantFailurePhase(error) == AiPhase.cancelled) {
                  return;
                }
                _auth.store.telemetry?.assistantTurn(
                  elapsed,
                  empty: empty,
                  error: error == null ? null : mapAssistantError(error),
                );
              },
              child: shell,
            ),
    );
  }

  late final _spoc = _buildSpoc();
  ({SpocFilesAccess? files, SpocClassroomAccess? classroom}) _buildSpoc() {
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
            downloadCourseZip: (items, current, onTransfer) => _auth.guard(
              () => delivery!.downloadCourseZip(items, current, onTransfer),
              operation: DiagnosticOperation.spocDownload,
            ),
          );
    final classroomAccess = classroom == null || spocFiles == null
        ? null
        : SpocClassroomAccess(
            service: classroom,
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
            exportSlides: (slides, {onProgress}) async {
              final session = await _auth.guard(
                () => prepareClassroomSlideExport(
                  slides: slides,
                  saver: saver,
                  onProgress: onProgress,
                ),
                operation: DiagnosticOperation.classroomSlides,
              );
              return _GuardedClassroomSlideExportSession(session, _auth);
            },
            exportNotes:
                ({
                  required metadata,
                  summary,
                  transcript,
                  required options,
                  required isCurrent,
                }) => _auth.guard(
                  () => exportClassroomNotes(
                    metadata: metadata,
                    summary: summary,
                    transcript: transcript,
                    options: options,
                    saver: saver,
                    isCurrent: isCurrent,
                  ),
                  operation: DiagnosticOperation.classroomSummary,
                ),
          );
    return (files: filesAccess, classroom: classroomAccess);
  }

  SpocFilesAccess? get spocFiles => _spoc.files;
  SpocClassroomAccess? get classroomAccess => _spoc.classroom;

  Future<ActionResult> spocSubmit(
    SpocSubmitAction action,
    String path,
    String name,
  ) => _auth.guard(
    () => _auth.spocSubmitAssignment(action: action, path: path, name: name),
  );
  Future<SpocSubmitFile?> pickSpocFile() =>
      pickSpocSubmitFile(_inputs().bhpanFilePicker);

  Future<ReadResult<List<Term>>> loadExamTerms(bool force) =>
      _auth.loadExamTerms(force);
  Future<ReadResult<List<Term>>> loadScheduleTerms(bool force) =>
      _auth.loadTerms(CoreSlotId.scheduleTerms, force);
  Future<ReadResult<List<Week>>> loadScheduleWeeks(String term, bool force) =>
      _auth.loadScheduleWeeks(term, force);

  late final CloudPrintAccess? cloudPrint = _buildCloudPrint();
  CloudPrintAccess? _buildCloudPrint() {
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

  late final RepairAccess? repairAccess = _buildRepairAccess();
  RepairAccess? _buildRepairAccess() {
    final service = _auth.repair;
    if (service == null) return null;
    return RepairAccess(service: service, pickPhoto: photoPicker?.pickPhoto);
  }

  Never _rethrowMailStorageError(
    Object error,
    StackTrace stack, {
    required String conflictMessage,
    required String failureTitle,
    required String failureMessage,
  }) {
    if (error is UiError) Error.throwWithStackTrace(error, stack);
    Error.throwWithStackTrace(
      error is LocalAccountConflict
          ? UiError(
              code: UbaaErrorCode.operationConflict,
              title: '账号状态已变化',
              message: conflictMessage,
            )
          : UiError(
              code: UbaaErrorCode.internalError,
              title: failureTitle,
              message: failureMessage,
            ),
      stack,
    );
  }

  late final MailAccess? mailAccess = _buildMailAccess();
  MailAccess? _buildMailAccess() {
    final service = _auth.mail;
    if (service == null) return null;
    final access = MailAccess(
      service: service,
      ensureRestored: () async {
        final restored = await _auth.restoreMailCredential();
        final status = restored ?? await service.bindingStatus();
        _setMailBound(status.bound);
        return status;
      },
      bind: (email, password) async {
        _auth.checkCurrent();
        final status = await service.verifyAndBind(
          email: email,
          password: password,
        );
        final resolvedEmail = status.email ?? email;
        final credentials = _auth.mailCredentials;
        if (credentials != null) {
          try {
            await credentials.saveMail(
              MailCredential(
                email: resolvedEmail,
                password: password,
                aliases: status.aliases,
              ),
            );
          } on Object catch (error, stack) {
            try {
              await service.clearCredential();
            } on Object {
              // 尽力撤回内存态，避免持久态与内存态不一致。
            }
            _rethrowMailStorageError(
              error,
              stack,
              conflictMessage: '当前账号状态已变化，请刷新后重新绑定',
              failureTitle: '保存邮箱专用密码失败',
              failureMessage: '验证已通过，但无法写入本机安全存储，请稍后重试',
            );
          }
        }
        _auth.recordCoreMailBinding(
          status,
          email: resolvedEmail,
          password: password,
        );
        _setMailBound(status.bound);
        return status;
      },
      addAlias: (alias) async {
        _auth.checkCurrent();
        final current = await service.bindingStatus();
        final status = await service.addAlias(
          bindingEpoch: current.bindingEpoch,
          alias: alias,
        );
        final credentials = _auth.mailCredentials;
        if (credentials != null) {
          try {
            await credentials.updateAliases(status.aliases);
          } on Object catch (error, stack) {
            final normalizedAlias = alias.trim().toLowerCase();
            final existedBefore = current.aliases.any(
              (item) => item.trim().toLowerCase() == normalizedAlias,
            );
            if (!existedBefore) {
              try {
                await service.removeAlias(
                  bindingEpoch: status.bindingEpoch,
                  alias: alias,
                );
              } on Object {
                // 尽力回滚 Core 内存中的新增别名，避免与安全存储不一致。
              }
            }
            _rethrowMailStorageError(
              error,
              stack,
              conflictMessage: '当前账号状态已变化，请刷新后重试',
              failureTitle: '保存邮箱别名失败',
              failureMessage: '别名验证已通过，但无法写入本机安全存储，请稍后重试',
            );
          }
        }
        _auth.markBackgroundGrantDirty();
        return status;
      },
      removeAlias: (alias) async {
        _auth.checkCurrent();
        final normalized = normalizeBuaaMailAddress(alias) ?? alias.trim();
        final current = await service.bindingStatus();
        final credentials = _auth.mailCredentials;
        final nextAliases = current.aliases
            .where((item) => item.toLowerCase() != normalized.toLowerCase())
            .toList(growable: false);
        var persisted = false;
        if (current.bound &&
            credentials != null &&
            nextAliases.length != current.aliases.length) {
          try {
            await credentials.updateAliases(nextAliases);
            persisted = true;
          } on Object catch (error, stack) {
            _rethrowMailStorageError(
              error,
              stack,
              conflictMessage: '当前账号状态已变化，请刷新后重试',
              failureTitle: '更新邮箱别名失败',
              failureMessage: '无法将别名变更写入本机安全存储，请稍后重试',
            );
          }
        }
        try {
          final status = await service.removeAlias(
            bindingEpoch: current.bindingEpoch,
            alias: normalized,
          );
          _auth.markBackgroundGrantDirty();
          return status;
        } on Object {
          if (persisted && credentials != null) {
            try {
              await credentials.updateAliases(current.aliases);
            } on Object {
              // 尽力回滚安全存储别名列表。
            }
          }
          rethrow;
        }
      },
      unbind: () async {
        _auth.checkCurrent();
        final credentials = _auth.mailCredentials;
        if (credentials != null) {
          try {
            await credentials.clearMail();
          } on Object catch (error, stack) {
            _rethrowMailStorageError(
              error,
              stack,
              conflictMessage: '当前账号状态已变化，请刷新后重试解绑',
              failureTitle: '解绑校园邮箱失败',
              failureMessage: '无法从本机安全存储清除邮箱专用密码，请稍后重试',
            );
          }
        }
        _auth.clearCoreMailBinding();
        _setMailBound(false);
        try {
          await service.clearCredential();
        } on Object {
          // Core 内存凭据在 clear_mail_credential 中已清除，继续清理 WebView。
        }
        try {
          await _inputs().media.webView.clearAllData();
        } on Object {
          // 忽略 WebView 清理异常。
        }
        await _auth.clearMailTemp?.call();
      },
      clearStoredCredential: ({int? failedBindingEpoch}) =>
          _auth.clearStoredMailIfStale(failedBindingEpoch: failedBindingEpoch),
      openExternalUrl: (uri) {
        final opener = _inputs().urlOpener;
        return opener != null ? opener(uri) : _inputs().openExternalUrl(uri);
      },
      pickAttachmentFile: pickBhpanFile,
      pickDownloadDestination: (name, isCurrent) => CourseFileSaver(
        _inputs().bhpanFileSaver,
        () => _auth.isActive,
      ).select(name, isCurrent),
      defaultEmailResolver: () =>
          defaultMailAddressForUser(_session.user.value),
      defaultSenderNameResolver: () =>
          switch (_session.user.value?.displayName?.trim()) {
            final name? when name.isNotEmpty => name,
            _ => null,
          },
      onMailboxMutated: () {
        if (_auth.isActive) {
          _auth.store.campusMetrics.markStale();
        }
      },
      boundListenable: _mailBound,
      canMuteSenders: () => !notificationAccess.state.value.ephemeralDisabled,
      isSenderMuted: (address) => notificationAccess.isMailSenderMuted(address),
      setSenderMuted: (address, {required muted}) async {
        if (muted) {
          return notificationAccess.muteMailSender(address);
        }
        await notificationAccess.unmuteMailSender(address);
        return true;
      },
    );
    return access;
  }

  Future<BhpanLocalFile?> pickBhpanFile() => _inputs().bhpanFilePicker.pick();
  Future<BhpanDownloadDestination?> pickBhpanDownload(
    String name,
    bool Function() isCurrent,
  ) => _inputs().bhpanFileSaver.select(name, isCurrent);
  Future<BhpanDownloadDestination?> Function(String, bool Function())?
  get previewBhpanFile => _inputs().bhpanFilePreviewer.isAvailable
      ? _inputs().bhpanFilePreviewer.select
      : null;

  UiError recordBhpanDeliveryFailure(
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

  Future<ReadResult<HealthCloudPage>> readHealthCloud(String? year) =>
      _auth.fetchHealthCloudPage(year: year);

  Future<ReadResult<DormitorySnapshot>> readDormitory() =>
      _auth.fetchDormitorySnapshot();

  Future<GradesAggregate> loadAllGrades(
    bool forceRefresh,
    void Function(GradesAggregate)? onProgress,
  ) => _grades.loadAllGrades(forceRefresh, onProgress);

  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      _auth.guard(() => _auth.libbookReserve(action));
  Future<ActionResult> libbookCancel(LibbookCancelAction action) =>
      _auth.guard(() => _auth.libbookCancelBooking(action));
  Future<ActionResult> libraryLoanRenew(LibraryLoanRenewRequest request) =>
      _auth.guard(() => _auth.libraryLoanRenew(request));
  Future<ActionResult> evaluationSubmit(List<EvaluationSubmitTarget> targets) =>
      _auth.guard(() => _auth.submitEvaluations(targets));

  Future<ActionResult> bhpanWrite(BhpanMutation mutation) =>
      _auth.guard(() => _auth.bhpanWrite(mutation));

  Future<void> onWriteCompleted(WriteOperation operation) async {
    // 评教由 Core 核对事件刷新。图书馆成功时会话已使槽位失效，结果未知时由写入入口只读核对。
    if (operation == WriteOperation.evaluationSubmitCourses) return;
    if (operation == WriteOperation.spocSubmitAssignment) {
      final detailIssue = await _auth.store.refreshVisibleDynamicResource(
        'spoc',
        userInitiated: true,
        forceRefresh: true,
      );
      await _auth.store.refreshCoreSlot(
        CoreSlotId.spocAssignments,
        userInitiated: false,
        forceRefresh: true,
      );
      if (!_auth.isActive) return;
      final issue = detailIssue ?? _auth.store.spocAssignments.value.issue;
      if (issue != null) throw issue;
      return;
    }
    if (operation.feature case final feature?) {
      final id = homeCoreSlots[feature];
      if (id == null) return;
      await _bindings.refreshHomeSource(feature);
      if (!_auth.isActive) return;
      if (_auth.store.coreSlot(id).value.issue case final error?) {
        throw error;
      }
    }
  }

  Future<void> refreshHome() async {
    if (_agenda.reopenIfFailed() case final reopening?) await reopening;
    await _bindings.refreshHome();
  }

  Future<ActionResult> bykcCourseAction(
    WriteOperation operation,
    int courseId,
  ) => _auth.guard(() => _auth.changeBykcCourse(operation, courseId));

  Future<ActionResult> bykcSign(BykcSignAction action) =>
      _auth.guard(() => _auth.bykcSignCourse(action));

  Future<BykcCourseImage> loadBykcCourseImage(String src) => _auth.guard(
    () => _auth.fetchBykcCourseImage(src),
    operation: DiagnosticOperation.bykcImage,
    background: true,
  );

  BykcCourseImageSaver? get saveBykcCourseImage {
    final saver = _inputs().media.galleryImageSaver;
    if (!saver.isAvailable) return null;
    return (bytes, name) => _auth.guard(() async {
      final result = await saver.save(bytes, name: name);
      return result == GalleryImageSaveResult.saved;
    }, operation: DiagnosticOperation.bykcImageSave);
  }
}

final class _SessionFinanceService implements FinanceService {
  const _SessionFinanceService(this._session);
  final AuthenticatedSession _session;

  @override
  Future<ReadResult<FinanceIncomes>?> cached() => _session.readCachedFinance();

  @override
  Future<ReadResult<FinanceIncomes>> refresh() =>
      _session.fetchFinanceIncomes();

  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  cachedPrivateReimbursements() =>
      _session.readCachedFinancePrivateReimbursements();

  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  refreshPrivateReimbursements() =>
      _session.fetchFinancePrivateReimbursements();
}

final class _GuardedClassroomSlideExportSession
    implements ClassroomSlideExportSession {
  const _GuardedClassroomSlideExportSession(this._inner, this._auth);

  final ClassroomSlideExportSession _inner;
  final AuthenticatedSession _auth;

  @override
  List<ClassroomSlideExportItem> get items => _inner.items;

  @override
  int get failedCount => _inner.failedCount;

  @override
  Future<Uint8List?> readPreviewBytes(int index) =>
      _inner.readPreviewBytes(index);

  @override
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  }) => _auth.guard(
    () => _inner.exportPdf(
      selectedIndices,
      suggestedFileName: suggestedFileName,
      onProgress: onProgress,
    ),
    operation: DiagnosticOperation.classroomSlides,
  );

  @override
  Future<void> dispose() => _inner.dispose();
}
