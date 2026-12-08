import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
import '../host_config.dart';
import '../local_data.dart';
import '../session_bindings.dart';
import '../spoc_files.dart';
import 'grade_score_watch.dart';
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
       _gradeWatch = gradeWatch ?? (() => null);

  final AppSession _session;
  final HostSessionBindings _bindings;
  final HostCallbackCache _cache;
  final HostFeatureInputs Function() _inputs;
  final HostLocalData Function() _localData;
  final HostStores Function() _stores;
  final Future<void> Function(LocalDataOwnerScope, String, String) _savePlace;
  final HostGradeScoreWatch? Function() _gradeWatch;

  ({
    AgendaBackend backend,
    String accountKey,
    int generation,
    AgendaService service,
  })?
  _agendaCache;
  late final FinanceService _financeService = _SessionFinanceService(_session);
  final ValueNotifier<
    ({AgendaService? service, AgendaFailure? failure, int revision})
  >
  _agendaState =
      ValueNotifier<
        ({AgendaService? service, AgendaFailure? failure, int revision})
      >((service: null, failure: null, revision: 0));
  late final ComputedListenable<AgendaLiveState> _agendaLiveState =
      ComputedListenable<AgendaLiveState>(
        dependencies: [
          _agendaState,
          _bindings.agendaRevision,
          _session.store.scheduleTerms,
          _session.store.scheduleWeeks,
          _session.store.importedSchedule,
        ],
        compute: () {
          final agenda = _agendaState.value;
          return AgendaLiveState(
            service: agenda.service,
            failure: agenda.failure,
            term: _currentAgendaTerm(),
            revision: agenda.revision + _bindings.agendaRevision.value,
          );
        },
      );
  final widgetReminder =
      ValueNotifier<({String? owner, YgdkReminderSettings settings})>((
        owner: null,
        settings: const YgdkReminderSettings(enabled: false),
      ));
  late final scheduleImports = HostScheduleImports(_session);
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    final cached = _agendaCache;
    _agendaCache = null;
    if (cached != null) unawaited(cached.service.dispose());
    _agendaLiveState.dispose();
    _agendaState.dispose();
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

  PlatformLocationProvider get locationProvider {
    final media = _inputs().media;
    return PermissionedLocationProvider(
      permissions:
          media.permissionGateway ?? const UnavailablePermissionGateway(),
      provider: media.locationProvider ?? const UnavailableLocationProvider(),
    );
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

  Future<T> _guardWrite<T>(Future<T> Function() run) async {
    try {
      return await run();
    } on Object catch (error) {
      final issue = error is UiError
          ? error
          : UbaaErrorMapper.fromObject(error);
      _session.reportSchoolError(issue);
      throw issue;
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
      fetchQr: (courseId, offset) =>
          _guardWrite(() => _session.fetchSigninQr(courseId, offset)),
      checkStatus: (courseId) =>
          _guardWrite(() => _session.checkSigninSigned(courseId)),
      scan: (target, confirmMismatch) => _guardWrite(() async {
        owner.checkCurrent();
        final handle = await _session.prepareSigninScan();
        try {
          final qrRaw = await scanSigninQr();
          if (qrRaw == null) return false;
          final parsed = _session.parseSigninScanQr(qrRaw);
          if (parsed.courseId != target && !await confirmMismatch()) {
            return false;
          }
          final result = await handle.commit(qrRaw);
          if (!result.success) {
            final msg = result.message.trim();
            throw UiError(
              code: UbaaErrorCode.businessRejected,
              title: '扫码签到失败',
              message: msg.isNotEmpty ? msg : '扫码签到未完成',
              retryable: false,
            );
          }
          try {
            await _session.store.refreshCoreSlot(
              CoreSlotId.signinToday,
              userInitiated: false,
            );
          } on Object {
            // 签到已提交成功，后置刷新失败不改判为签到失败。
          }
          return true;
        } finally {
          handle.cancel();
        }
      }),
      saveQr: canSave
          ? (png, name) => _guardWrite(() async {
              owner.checkCurrent();
              final result = await saver.save(png, name: name);
              return result == GalleryImageSaveResult.saved;
            })
          : null,
    );
    _cache.signin = (key: key, value: value);
    return value;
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
          ? (input) => _guardWrite(() => _session.ygdkSubmit(input))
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
      openLockDisplay: ({required userInitiated}) =>
          _guardWrite(_session.openCgyyLockDisplay),
      readLockDisplay: (session, {required userInitiated}) =>
          _guardWrite(session.read),
      loadPurposes: (forceRefresh) => _guardWrite(
        () => _session.fetchCgyyPurposes(forceRefresh: forceRefresh),
      ),
      hangzhou: HangzhouCgyyShellCallbacks(
        loadCaptcha: () => _guardWrite(_session.hangzhouCgyyCaptcha),
        submit: (input) =>
            _guardWrite(() => _session.hangzhouCgyySubmitReservation(input)),
        cancel: (action, reason) => _guardWrite(
          () => _session.hangzhouCgyyCancelOrder(action, reason: reason),
        ),
      ),
      loadDefaults: preferences?.read,
      saveDefaults: preferences?.save,
      cancel: (action) => _guardWrite(() => _session.cgyyCancelOrder(action)),
      submit: (input) =>
          _guardWrite(() => _session.cgyySubmitReservation(input)),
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

  AssignmentDetailAccess get assignmentAccess {
    final client = _session.activeClient;
    final currentInputs = _inputs();
    final key = (
      client,
      currentInputs.bhpanFilePicker,
      currentInputs.bhpanFileSaver,
      currentInputs.media.videoPlayback,
      currentInputs.urlOpener,
    );
    return _cache.resolveAssignmentAccess(
      key: key,
      create: () {
        final spocFiles = client?.spocFiles;
        final classroom = client?.classroom;
        final delivery = spocFiles == null
            ? null
            : SpocFilesDelivery(
                service: spocFiles,
                saver: currentInputs.bhpanFileSaver,
              );
        final filesAccess = spocFiles == null
            ? null
            : SpocFilesAccess(
                service: spocFiles,
                downloadFile: (file) =>
                    _guardWrite(() => delivery!.downloadAssignment(file)),
                downloadCourseFile: (file) =>
                    _guardWrite(() => delivery!.downloadCourse(file)),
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
                exportSlides: (slides, {onProgress}) =>
                    prepareClassroomSlideExport(
                      slides: slides,
                      saver: currentInputs.bhpanFileSaver,
                      onProgress: onProgress,
                    ),
              );
        return AssignmentDetailAccess(
          files: filesAccess,
          classroom: classroomAccess,
          submit: (action, path, name) => _guardWrite(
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
  ) => UbaaErrorMapper.fromObject(error);

  Future<HealthCloudPage> _readHealthCloud(String? year) async {
    try {
      return await _session.fetchHealthCloudPage(year: year);
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    } on UiError {
      rethrow;
    } on Object {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.internalError);
    }
  }

  String _currentAgendaTerm() {
    final weeks = _session.store.scheduleWeeks.value.data?.details;
    if (weeks != null) {
      for (final detail in weeks) {
        final p = detail.presentation;
        if (p is WeekPresentation && p.responseTerm.trim().isNotEmpty) {
          return p.responseTerm.trim();
        }
        if (p is WeekPresentation && p.requestTerm.trim().isNotEmpty) {
          return p.requestTerm.trim();
        }
      }
    }
    final terms = _session.store.scheduleTerms.value.data?.details;
    if (terms != null) {
      for (final detail in terms) {
        final p = detail.presentation;
        if (p is TermPresentation && p.selected && p.code.trim().isNotEmpty) {
          return p.code.trim();
        }
      }
    }
    return '';
  }

  AgendaService? _resolveAgendaService(LocalDataOwnerScope owner) {
    final backend = _session.agendaBackend;
    final generation = _session.accountGeneration;
    final agendaAccountId = (_session.localAccountId?.isNotEmpty == true)
        ? _session.localAccountId!
        : owner.accountKey;
    if (_disposed || backend == null || agendaAccountId.isEmpty) {
      final old = _agendaCache;
      _agendaCache = null;
      if (old != null) {
        unawaited(old.service.dispose());
        Future.microtask(() {
          if (!_disposed && _agendaCache == null) {
            _agendaState.value = (
              service: null,
              failure: null,
              revision: _agendaState.value.revision + 1,
            );
            _bindings.onAgendaStoreOpened(null);
          }
        });
      }
      return null;
    }
    final cached = _agendaCache;
    if (cached != null &&
        identical(cached.backend, backend) &&
        cached.accountKey == agendaAccountId &&
        cached.generation == generation) {
      return cached.service;
    }
    if (cached != null) unawaited(cached.service.dispose());
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(seconds: 3),
    );
    service.onFailure = (_, _) {};
    service.onRecoverAuth = (_, _, _) => _session.recoverAuthForAgendaSync();
    _agendaCache = (
      backend: backend,
      accountKey: agendaAccountId,
      generation: generation,
      service: service,
    );
    unawaited(_openAgendaService(service, agendaAccountId, generation));
    return service;
  }

  Future<void> _openAgendaService(
    AgendaService service,
    String accountId,
    int generation,
  ) async {
    Future.microtask(() {
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _agendaState.value = (
          service: service,
          failure: null,
          revision: _agendaState.value.revision + 1,
        );
      }
    });
    try {
      await service.openAccount(accountId);
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _agendaState.value = (
          service: service,
          failure: null,
          revision: _agendaState.value.revision + 1,
        );
        _bindings.onAgendaStoreOpened(service);
      }
    } on Object catch (error) {
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _agendaState.value = (
          service: service,
          failure: error is AgendaException
              ? error.failure
              : AgendaFailure.unavailable,
          revision: _agendaState.value.revision + 1,
        );
        _bindings.onAgendaStoreOpened(null);
      }
    }
  }

  AgendaAccess _agendaAccess(LocalDataOwnerScope owner) {
    _resolveAgendaService(owner);
    return _cache.resolveAgendaAccess(
      liveState: _agendaLiveState,
      onChanged: _bindings.notifyAgendaChanged,
      prepareSync: (action, now) {
        final current = _agendaState.value.service ?? _agendaCache?.service;
        if (current == null) {
          throw const AgendaException(AgendaFailure.inactive);
        }
        return current.prepareSync(action, now);
      },
      ensureSchedule: _bindings.ensureAgendaSchedule,
      saver: _inputs().agendaFileSaver,
    );
  }

  Future<GradesAggregate> _loadGraduateGrades(bool forceRefresh) async {
    const key = GradesOverviewKey();
    await _session.store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
    final res = slot.data;
    if (res?.overview case final GraduateGradesOverview overview) {
      return projectGraduateAggregate(
        overview,
        res?.resolvedRoute,
        evidence: res?.evidence,
      );
    }
    if (slot.issue != null) throw slot.issue!;
    return _loadFallbackGrades(forceRefresh: forceRefresh);
  }

  Future<GradesAggregate> _loadAllGrades({
    bool forceRefresh = false,
    void Function(GradesAggregate)? onProgress,
  }) async {
    if (_session.accountScope.value.academic == StudentKind.graduate) {
      final grad = await _loadGraduateGrades(forceRefresh);
      onProgress?.call(grad);
      return grad;
    }
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final termsSlot = _session.store.scheduleTerms.value;
    final termsResult = termsSlot.data;
    final termEntries = <(String code, String name)>[
      if (termsResult != null && termsResult.error == null)
        for (final detail in termsResult.details)
          if (detail.presentation case TermPresentation(
            :final code,
          ) when code.trim().isNotEmpty)
            (code.trim(), detail.title),
    ];
    if (termEntries.isEmpty) {
      return _loadFallbackGrades(forceRefresh: forceRefresh);
    }
    final currentTermCode = gradeCurrentTermCode(termsResult!.details);
    final reads = List<GradeTermRead?>.filled(termEntries.length, null);
    for (var i = 0; i < termEntries.length; i++) {
      final cached = _session.store
          .dynamicSlot<FeatureResult>(GradesTermKey(termEntries[i].$1))
          .value
          .data;
      if (cached != null) {
        reads[i] = GradeTermRead(
          code: termEntries[i].$1,
          name: termEntries[i].$2,
          result: cached,
        );
      }
    }
    GradesAggregate buildAggregate({UiError? error}) => GradesAggregate(
      currentTermCode: currentTermCode,
      termsEvidence: termsResult.evidence,
      error: error,
      terms: [
        for (var i = 0; i < termEntries.length; i++)
          reads[i] ??
              GradeTermRead(
                code: termEntries[i].$1,
                name: termEntries[i].$2,
                result: const FeatureResult.empty(),
              ),
      ],
    );
    if (!forceRefresh && reads.every((r) => r != null)) {
      final ready = buildAggregate();
      onProgress?.call(ready);
      return ready;
    }
    if (reads.any((r) => r != null)) onProgress?.call(buildAggregate());
    UiError? firstError;
    await Future.wait([
      for (var i = 0; i < termEntries.length; i++)
        () async {
          final key = GradesTermKey(termEntries[i].$1);
          await _session.store.refreshDynamicSlot<FeatureResult>(
            key,
            userInitiated: true,
            forceRefresh: forceRefresh,
          );
          final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
          firstError ??= slot.issue ?? slot.data?.error;
          final res =
              slot.data ??
              (slot.issue != null
                  ? FeatureResult.failure(slot.issue!)
                  : const FeatureResult.empty());
          reads[i] = GradeTermRead(
            code: termEntries[i].$1,
            name: termEntries[i].$2,
            result: res,
          );
          onProgress?.call(buildAggregate());
        }(),
    ]);
    return buildAggregate(error: firstError);
  }

  Future<GradesAggregate> _loadFallbackGrades({
    required bool forceRefresh,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.grades,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.grades.value;
    if (slot.issue != null) throw slot.issue!;
    final res = slot.data;
    if (res?.overview is GraduateGradesOverview) {
      return projectGraduateAggregate(
        res!.overview! as GraduateGradesOverview,
        res.resolvedRoute,
        evidence: res.evidence,
      );
    }
    return GradesAggregate(
      currentTermCode: null,
      termsEvidence: res?.evidence,
      terms: [
        if (res != null) GradeTermRead(code: '', name: '当前学期', result: res),
      ],
    );
  }

  GradesDetailAccess get gradesAccess {
    final watch = _gradeWatch();
    return _cache.resolveGradesAccess(
      loadAllGrades: _loadAllGrades,
      scoreNotice: watch?.notice,
      consumeNotice: watch?.consumeNotice,
    );
  }

  LibbookDetailAccess get libbookAccess => _cache.resolveLibbookAccess(
    reserve: (action) => _guardWrite(() => _session.libbookReserve(action)),
    cancel: (action) =>
        _guardWrite(() => _session.libbookCancelBooking(action)),
  );

  EvaluationDetailAccess get evaluationAccess => _cache.resolveEvaluationAccess(
    submit: (targets) =>
        _guardWrite(() => _session.evaluationSubmitCourses(targets)),
  );

  ShellWriteInputs get shellWrite => ShellWriteInputs(
    enabled: true,
    onBhpanWrite: (mutation) =>
        _guardWrite(() => _session.bhpanWrite(mutation)),
    onWriteCompleted: (operation) async {
      // 评教由 Core 核对事件统一刷新，覆盖部分成功和结果未知。
      if (operation == WriteOperation.evaluationSubmitCourses) return;
      if (operation.feature case final feature?) {
        await _bindings.onRetryFeature(feature);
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
    ihomeService: _session.ihome,
    healthCloudRead: _readHealthCloud,
    financeService: _financeService,
  );

  ShellLibraryInputs get shellLoans => ShellLibraryInputs(
    readLibraryLoans: _bindings.readLibraryLoans,
    onLibraryLoanRenew: (request) =>
        _guardWrite(() => _session.libraryLoanRenew(request)),
    libbookAccess: libbookAccess,
  );

  ShellReadInputs get shellReads => ShellReadInputs(
    snapshots: _bindings.initialSnapshots,
    snapshotListenables: _bindings.snapshotListenables,
    agendaEpoch: _agendaState.value.revision,
    onRefresh: _bindings.refreshHome,
    onRetryFeature: _bindings.onRetryFeature,
    onFeatureQuery: _cache.resolveFeatureQuery(_bindings.onFeatureQuery),
    onFeatureEnter: _bindings.onEnterFeature,
    onFeatureExit: _bindings.onExitFeature,
  );

  ShellDetailInputs shellDetails(LocalDataOwnerScope owner) =>
      ShellDetailInputs(
        agenda: _agendaAccess(owner),
        examAccess: examAccess,
        scheduleAccess: scheduleAccess,
        gradesAccess: gradesAccess,
        ygdkAccess: ygdkAccess(owner),
        cgyyAccess: cgyyAccess(owner),
        signinAccess: signinAccess(owner),
        evaluationAccess: evaluationAccess,
        assignmentAccess: assignmentAccess,
        onBykcCourseAction: _cache.resolveBykcCourseAction(
          (operation, courseId) => _guardWrite(() async {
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
          (action, {lat, lng}) => _guardWrite(() async {
            var nextLat = lat;
            var nextLng = lng;
            if (action.requiresCoordinates &&
                (nextLat == null || nextLng == null)) {
              final coords = await locationProvider.currentLocation();
              nextLat = coords?.lat;
              nextLng = coords?.lng;
            }
            final res = await _session.bykcSignCourse(
              action,
              lat: nextLat,
              lng: nextLng,
            );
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
  Future<FinanceSnapshot?> cached() async {
    try {
      return await _session.readCachedFinance();
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    }
  }

  @override
  Future<FinanceSnapshot> refresh() async {
    try {
      return await _session.fetchFinanceIncomes();
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    } on UiError {
      rethrow;
    } on Object {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.internalError);
    }
  }
}
